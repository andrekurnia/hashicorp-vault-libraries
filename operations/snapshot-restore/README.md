# Snapshot and restore — back up and recover Vault OSS integrated storage

**Edition:** Vault OSS (Community Edition) · **Minimum Vault version:** 1.15+ for the commands
used here (`vault operator raft snapshot save|inspect|restore -force`). Raft snapshot save and
restore have existed since integrated storage was introduced; older builds may lack
`snapshot inspect`, so check `vault operator raft snapshot -help` first.

## What it is

A Raft snapshot is a consistent, point-in-time archive of **all** Vault state held by the active
node of an integrated-storage cluster: every secrets engine mount and its data, auth methods,
policies, entities, tokens, leases, audit device configuration and the barrier keyring that
encrypts them.

| Operation | CLI | API |
|---|---|---|
| Save | `vault operator raft snapshot save <file>` | `GET /v1/sys/storage/raft/snapshot` |
| Inspect | `vault operator raft snapshot inspect <file>` | (local file only) |
| Restore | `vault operator raft snapshot restore [-force] <file>` | `POST /v1/sys/storage/raft/snapshot-force` (and `/snapshot` for the non-force check) |

The snapshot is encrypted with the cluster's barrier, so the file alone cannot be read without
the cluster's unseal shares (or its cloud KMS key for [auto-unseal](../auto-unseal/README.md)).
It is still the most sensitive artefact you own: anyone who obtains **both** the snapshot and a
quorum of unseal shares can read every secret, and tokens that existed at snapshot time —
including any root token — are inside it.

## When to use it / When NOT to use it

**Use it when**

- You take scheduled backups of a production cluster (the script and systemd timer in
  [`config/`](config/raft-snapshot.sh) are a working starting point).
- You are about to upgrade Vault, change nodes or tuning, rotate the seal, or run a bulk change
  that could go wrong.
- You run disaster-recovery drills: restore into a fully isolated cluster and prove the data,
  policies and mounts come back.
- You must rebuild a cluster after accidental deletion or storage corruption.

**When NOT to use it**

- Recovering one deleted secret or one wrong value: a snapshot restore is all-or-nothing and
  rolls the whole cluster back. Use KV v2 versioning, `vault kv rollback` or the engine's own
  recovery tools instead.
- High availability: snapshots are periodic copies, not synchronous redundancy. HA is covered in
  [`operations/raft-ha/`](../raft-ha/README.md).
- In-place "backup" on the same host or disk as the cluster: a snapshot that dies with the
  cluster is not a backup. Encrypt it and ship it offsite.
- Restoring onto a node that is still joined to the production cluster or reachable from
  production clients — the target must be isolated first.
- Copying data into a **different** running cluster as a migration shortcut.

## How it works

```
 Production cluster (quorum)                    Encrypted backup store (offsite)
 ┌────────────────────────────┐                ┌──────────────────────────────────┐
 │ active node                │  snapshot save │  raft-<timestamp>.snap.age       │
 │  GET /v1/sys/storage/raft/snapshot ─────────►  (age/gpg encrypted, retention)   │
 └────────────────────────────┘                └───────────────┬──────────────────┘
                                                               │ copy to isolated host
                                                               ▼
                               ┌──────────────────────────────────────────────────┐
                               │ Restore target: fresh, isolated cluster           │
                               │ 1. init with NEW temporary keys + temp root token │
                               │ 2. vault operator raft snapshot restore -force    │
                               │ 3. wait for server log lines                      │
                               │ 4. unseal with the ORIGINAL cluster's keys        │
                               │ 5. verify, then destroy the target                │
                               └──────────────────────────────────────────────────┘
```

- **Save streams through the API.** `snapshot save` asks the active node for a consistent
  snapshot; on standbys the CLI follows the redirect to the active node. The node must have
  quorum. The file is the raw snapshot archive — nothing else is added.
- **Restore is total.** Installing a snapshot replaces the entire state of the target cluster
  with the state at snapshot time. Anything written after the snapshot is lost, and tokens or
  leases that existed at snapshot time come back exactly as they were.
- **Why a freshly initialized target.** The documented procedure initializes a brand-new cluster
  with new storage and a new (temporary) root token, then restores on top of it. Because the
  target's new seal keys differ from the snapshot's, the restore must use `-force`; that flag
  bypasses the check that the target's Shamir or auto-unseal keys match the snapshot.
- **Unseal with the original keys.** After the restore is installed, the target is sealed with
  the **original** cluster's seal. Unseal it with the original unseal shares (or the same cloud
  KMS key, for auto-unseal). The temporary bootstrap keys from the fresh initialization are no
  longer relevant.
- **The command returns early.** `vault operator raft snapshot restore` exits as soon as Vault
  validates and accepts the file. The swap happens in the background; do not send traffic until
  the server logs show `post-unseal setup complete` and `vault is unsealed`.
- **Plugin binaries are not in the snapshot.** Catalog entries for external plugins are
  restored, but the binaries or `.zip` files in `plugin_directory` are not. Copy the matching
  plugin versions onto every target node before restoring, or plugin verification will stop the
  node from becoming active.
- **Large snapshots need longer timeouts.** Set `VAULT_CLIENT_TIMEOUT` for the CLI and raise
  `http_read_timeout` on the listener if save or restore exceeds the 30 second default.

## Prerequisites

- **Edition:** Vault OSS. Everything here works without an Enterprise license.
- **Version:** Vault 1.15+ on the source and on the restore target. The target must run the
  **same or a newer** version than the cluster that produced the snapshot.
- **Source access:** an operator token carrying [`policies/snapshot-operator.hcl`](policies/snapshot-operator.hcl)
  — `read` on `sys/storage/raft/snapshot`, `update` on `sys/storage/raft/snapshot-force`, `read`
  on `sys/storage/raft/configuration`. No `sudo` is required on these endpoints.
- **Backup host:** disk space for the archive, `age` (or `gpg`) for encryption at rest, and a
  retention policy. The provided [`config/raft-snapshot.sh`](config/raft-snapshot.sh) uses `age`.
- **Restore target:** a fresh Vault node with an empty data directory, its own TLS certificate,
  **no** `retry_join` to production, and no network path to production clients, load balancers or
  monitoring that could write to it. Template: [`config/restore-node.hcl`](config/restore-node.hcl).
- **Custodians:** at least three holders of the **original** cluster's unseal shares (or access
  to the original cloud KMS key) must be available to unseal the restored cluster.
- **Not a dev-server topic.** Snapshots need integrated storage, which `vault server -dev`
  (in-memory, local development only) does not provide. [`examples/basic/README.md`](examples/basic/README.md)
  runs two throwaway single-node Raft processes on loopback — a local lab only.

## Step-by-step walkthrough

### A. Save a snapshot (on the production cluster)

1. **Stream the snapshot from the active node** to a root-only directory on the backup host:

   ```bash
   export VAULT_ADDR="https://<VAULT_ADDR>:8200"
   export VAULT_TOKEN="<SNAPSHOT_OPERATOR_TOKEN>"

   umask 077
   VAULT_CLIENT_TIMEOUT=10m \
     vault operator raft snapshot save "/var/backups/vault/raft-$(date -u +%Y%m%dT%H%M%SZ).snap"
   ```

   Do not run this where the backup host is the only copy: the snapshot must leave the cluster
   boundary.

2. **Inspect the file** before trusting it. `inspect` prints a table with the key count and
   space used; an empty or truncated archive fails here:

   ```bash
   vault operator raft snapshot inspect "<SNAPSHOT_FILE>"
   ```

3. **Encrypt at rest and ship offsite.** The file is already encrypted with the barrier, but it
   contains tokens and is only as safe as the unseal shares are. Encrypt again with a key the
   Vault operators do not hold:

   ```bash
   age -r "<AGE_RECIPIENT>" -o "<SNAPSHOT_FILE>.age" "<SNAPSHOT_FILE>"
   shred -u "<SNAPSHOT_FILE>"                  # never keep the plaintext archive on disk
   ```

   [`config/raft-snapshot.sh`](config/raft-snapshot.sh) automates steps 1–3 plus local pruning;
   [`config/raft-snapshot.service`](config/raft-snapshot.service) and
   [`config/raft-snapshot.timer`](config/raft-snapshot.timer) run it every six hours. That
   schedule fixes your recovery point objective: with six-hourly snapshots you can lose up to
   six hours of writes.

### B. Restore into an isolated cluster

4. **Isolate the target.** Provision a new host (or an isolated network segment) that production
   clients, load balancers, monitoring and automation cannot reach, and that cannot reach
   production. Write [`config/restore-node.hcl`](config/restore-node.hcl) to its configuration
   path — empty data directory, no `retry_join`, its own certificate. Copy the encrypted snapshot
   and the matching external plugin binaries to the host.

5. **Start Vault on the target and initialize it freshly.** This is a temporary bootstrap that
   the restore is about to overwrite:

   ```bash
   # On the restore host (terminal A):
   vault server -config=/etc/vault.d/restore-node.hcl

   # On the operator workstation (terminal B):
   export VAULT_ADDR="https://<RESTORE_HOSTNAME>:8200"
   vault operator init -key-shares=5 -key-threshold=3
   # Store the TEMPORARY unseal keys and root token for this step only, e.g. in a password manager.
   export VAULT_TOKEN="<TEMP_ROOT_TOKEN>"
   vault operator unseal "<TEMP_UNSEAL_KEY_1>"
   vault operator unseal "<TEMP_UNSEAL_KEY_2>"
   vault operator unseal "<TEMP_UNSEAL_KEY_3>"
   vault status                                 # Sealed: false, fresh empty cluster
   ```

6. **Force-restore the snapshot:**

   ```bash
   vault operator raft snapshot restore -force "<RESTORE_HOST>/var/backups/raft-<TIMESTAMP>.snap"
   ```

   Use `-force` because the target was initialized with new keys that do not match the snapshot.
   Without `-force`, Vault refuses to install a snapshot whose seal keys differ.

7. **Wait, then unseal with the ORIGINAL unseal keys.** The restore tears down subsystems and
   swaps the database in the background; the target becomes sealed with the original cluster's
   barrier. Watch the target's server log for the restore and unseal progress, then have three
   original key holders unseal it:

   ```bash
   vault operator unseal "<UNSEAL_KEY>"          # original cluster key 1 of 3
   vault operator unseal "<UNSEAL_KEY>"          # original cluster key 2 of 3
   vault operator unseal "<UNSEAL_KEY>"          # original cluster key 3 of 3
   vault status                                 # Sealed: false, same version and data as source
   ```

   Do not resume any real traffic until the server log shows `post-unseal setup complete` and
   `vault is unsealed`. On an auto-unseal cluster the node unseals itself with the same KMS key
   the source used; the original **recovery** keys are used for `generate-root`, not for unseal.

8. **Verify the restored state** with read-only commands and compare it with what the source
   held at snapshot time:

   ```bash
   vault secrets list -detailed                 # mounts, plugins, default/max lease TTLs
   vault auth list -detailed                    # auth methods
   vault policy list                            # policies, including snapshot-operator
   vault audit list -detailed                   # audit devices
   vault read sys/health                        # active and unsealed
   ```

   The temporary root token from step 5 no longer exists: the snapshot replaced the token store.
   Authenticate with a token that existed at snapshot time, or generate a new root token with
   [`operations/rekey/`](../rekey/README.md).

## Verification

[`verify.sh`](verify.sh) runs read-only checks with the snapshot operator token: it confirms the
node is unsealed, the Raft peer is visible, and the token's effective capabilities on the
snapshot endpoints. Run it against the **source** before taking a backup and against the
**restored target** after step 7:

```bash
export VAULT_ADDR="https://<VAULT_ADDR>:8200"
export VAULT_TOKEN="<SNAPSHOT_OPERATOR_TOKEN>"
bash verify.sh
```

Expected output shape:

| Check | Command | Expected |
|---|---|---|
| Node state | `vault status -format=json` | `"initialized": true`, `"sealed": false` |
| Raft membership | `vault operator raft list-peers` | at least one peer, `voter=true` |
| Current token | `vault token lookup -format=json` | `policies` includes `snapshot-operator`, `ttl` counts down from 30m |
| Save capability | `vault token capabilities sys/storage/raft/snapshot` | `[read]` |
| Restore capability | `vault token capabilities sys/storage/raft/snapshot-force` | `[update]` |
| No excess privilege | `vault token capabilities sys/policy` | `[deny]` |
| Snapshot file | `vault operator raft snapshot inspect <FILE>` | table with a non-zero key count |

For the restore drill itself, the acceptance checks are: the target is unsealed, the mount table
and policy list match the source at snapshot time, and a controlled read (for example KV
metadata, never a secret value) returns the expected version metadata.

## Rotation and revocation

Full commands are in [`rotate-revoke.md`](rotate-revoke.md). Summary:

- **Snapshot encryption keys:** rotate the `age` (or `gpg`) recipient on a schedule, re-encrypt
  the most recent archives under the new recipient, and destroy the old private key only after
  the last archive encrypted to it has expired.
- **Retention:** delete archives older than the retention window; the script prunes local copies
  after `KEEP_DAYS` (default 14). Keep at least one copy outside the cluster's failure domain.
- **Operator tokens:** the snapshot token is short-lived (`-ttl=30m -max-ttl=2h`); issue a new
  one for the timer's env file or auth method and revoke the old one by accessor.
- **Unseal keys:** after `vault operator rekey` the **old** unseal keys still restore snapshots
  taken before the rekey. Take a fresh snapshot right after the rekey and either destroy
  pre-rekey snapshots or keep the old shares in escrow until those archives expire.
- **Tokens and leases inside a restored snapshot:** every token that existed at snapshot time is
  valid again on the restored cluster, and every lease issued after the snapshot is gone. After a
  restore, revoke the tokens you do not recognise and re-issue workloads.
- **Temporary bootstrap material:** the target's temporary unseal keys and root token from step
  5 are overwritten by the restore; destroy any copy you wrote down, and destroy the restore
  target itself once verification is complete.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `restore` refuses with a seal or keyring mismatch | Target was initialized with different unseal keys or a different auto-unseal key than the snapshot. | Use `-force` on a target that is deliberately isolated and freshly initialized; never use `-force` on a live cluster. |
| Restore command returns, but every request says `Vault is sealed` | Expected: the restore swaps the barrier and seals the node with the original keys. | Wait for the server log to settle, then unseal with the **original** cluster's shares (or let the original KMS key auto-unseal it). |
| Target never becomes active after restore | External plugin binary missing from `plugin_directory`, or a plugin version mismatch stops plugin verification. | Copy the exact plugin versions from the source onto every target node, restart Vault, unseal again. |
| `snapshot save` or `restore` times out on a large dataset | CLI timeout (`VAULT_CLIENT_TIMEOUT`) or listener `http_read_timeout` (default 30s) is shorter than the transfer. | Re-run with `VAULT_CLIENT_TIMEOUT=30m`; raise `http_read_timeout` in the listener stanza on the target. |
| `permission denied` on `sys/storage/raft/snapshot` or `snapshot-force` | Token lacks `snapshot-operator`, or has only `read` and attempts a restore. | Check `vault token capabilities` on both paths; issue a token with [`policies/snapshot-operator.hcl`](policies/snapshot-operator.hcl). |
| `snapshot save` fails on a standby address | The node cannot reach the active node to serve the request. | Point `VAULT_ADDR` at the active node or a load balancer that forwards; check `vault read sys/health` for `474`. |
| `snapshot inspect` fails or prints zero keys | Truncated download, wrong file (for example a `.age` file instead of the decrypted `.snap`), or disk full during save. | Decrypt first, re-check free space, and re-take the snapshot; never trust an uninspected archive. |
| Restored cluster has state you did not expect or split-brain behaviour | The target was not isolated, or a node still had a `retry_join` pointing at production. | Destroy the target, start again on an isolated network with [`config/restore-node.hcl`](config/restore-node.hcl) as the template. |
| A restored token works, but dynamic credentials are rejected by the backing system | Leases issued after the snapshot no longer exist; credentials that were revoked or rotated outside Vault after the snapshot point at stale objects. | Re-issue dynamic credentials on the restored cluster, then revoke the old leases on the backing system. |

## Security notes

- **Snapshots are crown jewels.** They contain every encrypted secret and every token. Store
  them encrypted again (`age`/`gpg`) on storage that Vault operators cannot browse, with access
  logged and retention enforced.
- **Unseal shares and backups must not live together.** A snapshot plus a quorum of shares is
  equivalent to root. Keep escrowed shares in a separate system from backup archives.
- **Least privilege.** [`policies/snapshot-operator.hcl`](policies/snapshot-operator.hcl) grants
  exactly three paths and no `sudo`. Backup automation uses a short-lived token, never a root
  token — and never a token with `sys/policy` or `sys/mounts` write access.
- **Restore targets are temporary and isolated.** Treat the restore host as a production-grade
  secret store while it is unsealed: one operator, audited access, destroyed after the drill.
  A restored cluster carries the source cluster's audit configuration, so its audit logs must
  go somewhere that does not collide with the source's.
- **Tokens resurrect.** Choose the snapshot time deliberately: root tokens that existed then are
  valid again. Revoke idle root tokens before taking long-lived snapshots.
- **Recovery point objective.** A backup schedule is a promise about data loss. Six-hourly
  snapshots mean up to six hours of writes can be lost; state the RPO in the runbook and alert
  when the timer fails.
- **Enterprise boundary.** Automated snapshot management, cloud snapshot storage targets and
  load-into-cluster snapshot features are **Vault Enterprise** capabilities; they are not used
  or required here.

## Related

- Runnable lab: [`examples/basic/README.md`](examples/basic/README.md)
- Policy: [`policies/snapshot-operator.hcl`](policies/snapshot-operator.hcl)
- Config: [`config/raft-snapshot.sh`](config/raft-snapshot.sh),
  [`config/raft-snapshot.service`](config/raft-snapshot.service),
  [`config/raft-snapshot.timer`](config/raft-snapshot.timer),
  [`config/restore-node.hcl`](config/restore-node.hcl)
- Verification: [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling operations topics: [Raft HA](../raft-ha/README.md) · [auto-unseal](../auto-unseal/README.md) ·
  [rekey](../rekey/README.md) · [audit devices](../audit/README.md) · [upgrades](../upgrades/README.md) ·
  [incident runbooks](../runbooks/README.md)
- Background: [`vault-core`](../../vault-core/README.md)
- Use cases: [C1.12 Raft snapshot and restore](../../use-cases/common/C1.12-raft-snapshot-and-restore.md) ·
  [H1.2 backup, restore and DR drill](../../use-cases/heavy/H1.2-backup-restore-dr-drill.md)
