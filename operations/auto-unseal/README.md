# Auto-unseal — cloud KMS auto-unseal for Vault OSS

**Edition:** Vault OSS (Community Edition) · **Minimum Vault version:** 1.15+ for the commands
and configuration shown. Auto-unseal for AWS KMS, Azure Key Vault and GCP Cloud KMS is available
in all current Vault OSS releases, and the `disabled` flag used during seal migration has existed
since Vault 1.5.1. HSM/PKCS#11 auto-unseal is a **Vault Enterprise** feature — see
[HSM auto-unseal](../enterprise/seal-wrap/README.md).

## What it is

With the default Shamir seal, a restarted Vault node stays sealed until a threshold of operators
submit their unseal shares. **Auto-unseal** replaces that manual step with a cloud key
management service: Vault encrypts its root key with a key held in AWS KMS, Azure Key Vault or
GCP Cloud KMS, and on every start it calls that service to decrypt the root key. A node with
working KMS access comes up unsealed with no human in the loop.

Initialization then produces **recovery keys** instead of unseal keys. Recovery keys authorize
the quorum operations that still need human approval — generating a root token, rekeying the
recovery key, migrating seals — but they **cannot** decrypt the root key, so they cannot unseal
Vault while the KMS is unavailable.

## When to use it / When NOT to use it

**Use it when**

- Your Vault nodes restart unattended (patching, autoscaling, instance replacement, power
  events) and an operator cannot be awake for every reboot.
- You run a multi-node Raft cluster where every node restart and every new node would otherwise
  need a threshold of custodians.
- You want unseal authorization tied to a cloud identity (IAM role, managed identity, service
  account) that you already govern, log and revoke centrally.
- You can accept the lifecycle dependency on a cloud KMS and have controls around it.

**When NOT to use it**

- The cluster must start with no dependency on an external service (air-gapped, sovereign or
  isolated networks). Shamir shares remain the right seal there.
- You cannot protect the KMS key from deletion or outage: a KMS outage stops unsealing, and a
  permanently deleted key makes the cluster unrecoverable, even from snapshots.
- Your organisation requires a hardware security module to hold the root key: that is
  **Vault Enterprise** — see [HSM auto-unseal](../enterprise/seal-wrap/README.md).
- You only need to avoid re-entering shares after a reboot in a lab: the dev server is already
  always unsealed (in-memory, local development only) and has no seal at all.
- Auto-unseal is not a backup strategy. Snapshots still need the same seal to restore — see
  [`operations/snapshot-restore/`](../snapshot-restore/README.md).

## How it works

```
   vault node starts (sealed)
        │  reads the KMS-wrapped root key from Raft storage
        ▼
   seal "awskms" | "azurekeyvault" | "gcpckms"   (configured in vault.hcl)
        │  authenticated KMS call using the node's cloud identity
        ▼
   cloud KMS key  ── never leaves the KMS; access governed by IAM/key policy
        │  returns the unwrapped root key
        ▼
   barrier unseals → node serves requests (active or standby), no operator action
```

- **One seal per cluster.** Every node runs the same seal stanza pointing at the same KMS key;
  a joining or restarted node unseals itself as soon as its KMS call succeeds.
- **Initialization with recovery keys.** On an auto-unseal cluster run
  `vault operator init -recovery-shares=5 -recovery-threshold=3`. Vault prints five recovery
  keys and the initial root token — there are no unseal keys. The node is already unsealed after
  initialization.
- **What recovery keys can do.** Recovery keys (3 of 5) authorize
  `vault operator generate-root`, rekeying the recovery key itself
  (`vault operator rekey -target=recovery`, API prefix `/sys/rekey-recovery-key`), and seal
  migration. They cannot reconstruct the root key and cannot unseal a node.
- **Cloud identity is the unseal credential.** The KMS call is authenticated by the identity
  attached to the node (AWS IAM role or instance profile, Azure managed identity, GCP service
  account). Permissions are narrow: AWS needs `kms:Encrypt`, `kms:Decrypt`, `kms:DescribeKey` on
  the key; GCP needs `cloudkms.cryptoKeyVersions.useToEncrypt`,
  `cloudkms.cryptoKeyVersions.useToDecrypt` and `cloudkms.cryptoKeys.get` (described in the
  provider docs by `roles/cloudkms.cryptoKeyEncrypterDecrypter`); Azure needs the node's
  identity to be allowed to wrap and unwrap with the Key Vault key.
- **KMS key rotation works transparently.** Rotating the cloud key (or its versions) does not
  require re-initializing Vault: existing data is decrypted with the version it was wrapped
  with, and new data uses the current version. Never disable or delete old key versions that
  Vault data still references.
- **`vault status` / `sys/seal-status`** report the seal type (`awskms`, `azurekeyvault`,
  `gcpckms`), initialized/sealed flags and recovery-share state. `type: shamir` after you expected
  auto-unseal means the stanza is not active on that node.

## Prerequisites

- **Edition:** Vault OSS. Everything in this folder works without an Enterprise license.
- **Version:** Vault 1.15+ on every node, same version across the cluster.
- **Cloud KMS key:** one symmetric key per Vault cluster (separate keys per environment), with
  deletion protection and usage alerting in place. Create it through your organisation's normal
  cloud process before starting Vault.
- **Cloud identity for every node:** an attached IAM role/instance profile (AWS), managed
  identity (Azure) or service account (GCP) with only the permissions listed above. Static
  credentials are a fallback, never the default — and if they must be used, reference them
  indirectly (`file://` or `env://` values) rather than writing them in `vault.hcl`.
- **Configuration:** pick the stanza for your cloud —
  [`config/vault-awskms.hcl`](config/vault-awskms.hcl),
  [`config/vault-azurekeyvault.hcl`](config/vault-azurekeyvault.hcl) or
  [`config/vault-gcpckms.hcl`](config/vault-gcpckms.hcl) — plus
  [`config/aws-iam-policy.json`](config/aws-iam-policy.json) for the minimal AWS permissions.
- **Recovery key custodians:** five people who will each hold one recovery share offline, any
  three of whom can act.
- **Cluster context:** storage, listener and `retry_join` settings come from
  [`operations/raft-ha/`](../raft-ha/README.md). The seal stanza is the only difference.
- **Not runnable on a dev server.** `vault server -dev` is in-memory, always unsealed and local
  development only. The walkthrough in [`examples/basic/README.md`](examples/basic/README.md)
  needs a fresh Vault node that can reach a cloud KMS; no cloud calls are made by this repository.

## Step-by-step walkthrough

### A. Fresh cluster with auto-unseal (AWS KMS shown; Azure and GCP are identical in shape)

1. **Install the seal stanza on every node.** Copy the relevant config file to
   `/etc/vault.d/vault.hcl` on each node, merge in the Raft `storage`, `listener`, `retry_join`,
   `api_addr` and `cluster_addr` values from [`operations/raft-ha/config/vault.hcl`](../raft-ha/config/vault.hcl),
   and replace every `<PLACEHOLDER>` (`<KMS_KEY_ID>`, `<NODE_ID>`, peer hostnames, TLS paths).

   For Azure, prefer a managed identity and omit `client_id`/`client_secret`; for GCP, omit
   `credentials` and rely on the attached service account (`GOOGLE_APPLICATION_CREDENTIALS` or
   application default credentials).

2. **Start the first node and check its seal state:**

   ```bash
   sudo systemctl start vault
   export VAULT_ADDR="https://<NODE_1_HOSTNAME>:8200"
   vault status                     # Initialized: false, Sealed: true, Seal Type: awskms
   ```

3. **Initialize with recovery keys — not unseal keys:**

   ```bash
   vault operator init -recovery-shares=5 -recovery-threshold=3
   ```

   The output lists `Recovery Key 1` … `Recovery Key 5` and the `Initial Root Token`. There is
   no `Unseal Key` line. Distribute the five recovery keys to five custodians and store them
   offline; any three can authorize root-token generation.

   The node unseals itself through KMS immediately after initialization — do **not** run
   `vault operator unseal`:

   ```bash
   vault status                     # Sealed: false, Seal Type: awskms
   ```

4. **Start the remaining nodes with the same seal stanza.** Each joins the Raft cluster and
   auto-unseals with the same KMS key, with no operator action:

   ```bash
   sudo systemctl start vault                       # on vault-2 and vault-3
   VAULT_ADDR="https://<NODE_2_HOSTNAME>:8200" vault status   # Sealed: false after join
   vault operator raft list-peers                   # 3 voters expected
   ```

5. **Create least-privilege tokens and retire the bootstrap root token.** Write the two
   reference policies in [`policies/`](policies/):

   ```bash
   export VAULT_TOKEN="<ROOT_TOKEN>"
   vault policy write seal-status-reader policies/seal-status-reader.hcl
   vault policy write seal-operator      policies/seal-operator.hcl

   # Monitoring token: 1 hour TTL, read-only on seal status, health and leader.
   vault token create -policy=seal-status-reader \
     -ttl=1h -max-ttl=24h -display-name=seal-monitor -field=token > /tmp/seal-monitor-token

   # Break-glass operator token: 15 minute TTL, issue only during an incident and store
   # it in the break-glass vault, not on the Vault hosts.
   vault token create -policy=seal-operator \
     -ttl=15m -max-ttl=1h -display-name=seal-breakglass -field=token > /tmp/seal-breakglass-token

   vault token revoke "<ROOT_TOKEN>"
   ```

   There is intentionally **no policy for unsealing**: `sys/unseal` and `sys/init` are
   unauthenticated bootstrap endpoints authorized by key material, not by a token, and KMS
   unsealing is authorized by the node's cloud identity.

6. **Prove that restarts no longer need humans.** Restart a standby node and watch it come back
   unsealed without any `vault operator unseal`:

   ```bash
   sudo systemctl restart vault                     # on a standby node
   VAULT_ADDR="https://<NODE_2_HOSTNAME>:8200" vault status   # Sealed: false, no unseal step
   ```

   If that node cannot reach KMS or lacks permissions it stays sealed and logs the KMS error;
   fix the identity or network and restart the process.

### B. Migrate an existing Shamir-sealed cluster to auto-unseal

Seal migration requires a brief cluster-wide downtime and **both** seals to be available during
the migration: the old Shamir shares and the new KMS key. This is the Vault 1.5.1+ procedure for
integrated storage; do it in a maintenance window.

1. **Back up first.** Take a snapshot and inspect it (see
   [`operations/snapshot-restore/`](../snapshot-restore/README.md)). Keep it off the cluster.
2. **Migrate one standby at a time.** For each standby: stop Vault, add the `seal` stanza to its
   configuration (the old Shamir shares stay valid), start Vault, and submit the old shares with
   the `-migrate` flag:

   ```bash
   # On the standby node, with VAULT_ADDR pointing at that node:
   vault operator unseal -migrate "<UNSEAL_KEY>"    # old Shamir share 1 of 3
   vault operator unseal -migrate "<UNSEAL_KEY>"    # old Shamir share 2 of 3
   vault operator unseal -migrate "<UNSEAL_KEY>"    # old Shamir share 3 of 3
   ```

   Each migrated node must be healthy again before you touch the next one — restarting several
   standbys at once can lose Raft quorum. The old Shamir shares become the recovery keys of the
   auto-seal cluster after the migration completes.
3. **Step down the active node.** One of the migrated standbys becomes active and performs the
   migration; watch its server log for completion:

   ```bash
   vault operator step-down                          # update + sudo on sys/step-down
   ```
4. **Reconfigure the old active node.** Once the migration has completed and propagated, stop
   the old active node, change its configuration to the auto-seal stanza only, and start it; it
   auto-unseals.
5. **Clean up and verify.** Update every node's configuration to contain only the new `seal`
   stanza. Confirm with `vault status` (`Seal Type: awskms`), `vault operator raft list-peers`
   and `bash verify.sh`.

Migrating between two auto-seal configurations requires `disabled = true` on the old `seal` block
plus the new block; the Vault documentation notes that AWS KMS to AWS KMS migration of the same
type is not supported. Treat that as a separate change with its own backup.

## Verification

[`verify.sh`](verify.sh) runs read-only checks that work with the monitoring token: it confirms
the node is unsealed, reports the active seal type and fails if the cluster is still on Shamir
while you expect auto-unseal.

```bash
export VAULT_ADDR="https://<NODE_1_HOSTNAME>:8200"
export VAULT_TOKEN="$(cat /tmp/seal-monitor-token)"
bash verify.sh
```

Expected output shape:

| Check | Command | Expected |
|---|---|---|
| Seal type | `vault status -format=json` | `"type": "awskms"` (or `azurekeyvault` / `gcpckms`), `"sealed": false` |
| Seal status | `vault read -format=json sys/seal-status` | `"initialized": true`, `"sealed": false`, `"migration": false` |
| Health | `vault read -format=json sys/health` | `"initialized": true`, `"sealed": false` |
| Leader | `vault read -format=json sys/leader` | `"ha_enabled": true` (Raft HA), leader addresses populated |
| Monitoring token scope | `vault token capabilities sys/seal` | `[deny]` |
| Monitoring token scope | `vault token capabilities sys/seal-status` | `[read]` |
| Recovery shares (operator view) | `vault read sys/seal-status` | recovery share count matches the init flags |

To confirm restarts are truly hands-free, restart one standby and re-run `verify.sh` against it:
status must return to unsealed with no `vault operator unseal` in between.

## Rotation and revocation

Full commands are in [`rotate-revoke.md`](rotate-revoke.md). Summary:

- **Cloud KMS key:** rotate on your cloud schedule (AWS KMS automatic rotation, Azure Key Vault
  rotation policy, GCP Cloud KMS rotation). Vault keeps working as long as old key versions that
  wrapped existing data are neither disabled nor destroyed. Never schedule deletion of the key
  Vault depends on.
- **Recovery keys:** re-split with `vault operator rekey -init -target=recovery` and complete it
  with a quorum of current recovery keys (API prefix `/sys/rekey-recovery-key`). Recovery keys
  are also how you authorize `vault operator generate-root` to replace a lost or retired root
  token — see [`operations/rekey/rotate-revoke.md`](../rekey/rotate-revoke.md).
- **Tokens:** the monitoring token is short-lived (`-ttl=1h -max-ttl=24h`); the break-glass token
  is single-incident (`-ttl=15m -max-ttl=1h`). Revoke both by accessor after use.
- **Node cloud identity:** rotate/revoke the IAM role session, managed identity federated
  credential or service account key at the cloud level; Vault re-authenticates on the next KMS
  call and on restart.
- **Migration away (auto-unseal to Shamir):** supported through the same `-migrate` procedure
  with recovery keys and `disabled = true` on the old seal block; plan downtime and a snapshot.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Node stays `Sealed: true` after start | KMS call failed: no route to the KMS endpoint, missing or wrong cloud identity, key disabled. | Read the node log (`journalctl -u vault`); confirm the identity is attached and the key is enabled; test KMS connectivity from the node. The node unseals as soon as a call succeeds (restart after fixing). |
| `vault status` shows `Seal Type: shamir` after adding the stanza | The cluster was initialized with Shamir; adding a `seal` block does not convert it, and a config error can also leave the old seal active. | Follow the migration procedure in step B; check the log for configuration parse errors. |
| `vault operator init` printed unseal keys, not recovery keys | The `seal` stanza is missing or not loaded on that node. | Fix the configuration, wipe the accidental cluster and re-initialize with `-recovery-shares=5 -recovery-threshold=3`. |
| `vault operator unseal "<RECOVERY_KEY>"` does not unseal the node | Recovery keys cannot decrypt the root key; they are not unseal keys. | Restart the Vault process on that node so auto-unseal runs again. After `vault operator seal` via API a node stays sealed until restart. |
| KMS key disabled, pending deletion or deleted | The key that wraps the root key is unavailable. | Re-enable, cancel deletion or restore the key through the cloud provider while its deletion window allows. If the key is permanently destroyed, the cluster is unrecoverable — rebuild and restore a snapshot into a cluster using a key you control. |
| GCP: auto-unseal fails after key rotation | An old crypto key version was disabled or destroyed; GCP requires old versions to stay enabled for decrypting older data. | Re-enable the old key version; never disable key versions that Vault data references. |
| `permission denied` when sealing or stepping down | Token lacks `seal-operator` (needs `update` plus `sudo` on `sys/seal` and `sys/step-down`). | Issue a break-glass token with [`policies/seal-operator.hcl`](policies/seal-operator.hcl) for the incident, then revoke it. |
| Quorum lost during seal migration | More than one node was reconfigured or restarted at the same time. | Finish one node at a time and wait for it to be healthy; if quorum is already lost, restore the pre-migration snapshot. |
| All recovery keys lost | They cannot be re-derived from the KMS key or a root token. | Preventive: escrow five shares with different custodians. A working root token can still operate Vault, but `generate-root` and recovery rekey need the recovery threshold. |
| Requests fail with permission errors from KMS after moving to a new cloud account or role | The new identity is not in the key policy or lacks the required permissions. | Grant `kms:Encrypt`, `kms:Decrypt`, `kms:DescribeKey` (AWS) or the equivalent GCP/Azure permissions to the new identity. |

## Security notes

- **The KMS key policy is your new unseal ceremony.** Only Vault node identities should be able
  to encrypt, decrypt and describe the key. Separate keys per cluster and per environment.
  Alert on key policy changes, `DisableKey`, `ScheduleKeyDeletion` and unusual `Decrypt` volume
  in the cloud audit log.
- **A permanently deleted key destroys the cluster.** Not even a snapshot can be restored without
  the original seal: snapshots are wrapped by the same root key the KMS protects. Protect the key
  with deletion protection and break-glass approval; never grant key deletion to the Vault node
  identity itself.
- **Prefer identity over secrets.** Attached IAM roles, managed identities and service accounts
  avoid storing long-lived credentials on Vault hosts. If static credentials are unavoidable,
  reference them indirectly (`file://` or `env://`) and restrict file permissions.
- **Recovery keys are not unseal keys, but they are still high-value.** Five shares, threshold
  three, held by five different custodians offline. They authorize root-token generation and
  recovery rekeying; they cannot unseal, and they must never be stored with snapshots.
- **Least privilege for tokens.** Monitoring uses [`policies/seal-status-reader.hcl`](policies/seal-status-reader.hcl)
  (`read` on `sys/seal-status`, `sys/health`, `sys/leader`). The break-glass token with
  [`policies/seal-operator.hcl`](policies/seal-operator.hcl) exists only for the duration of an
  incident: `sudo` appears only on `sys/seal` and `sys/step-down`, the two root-protected
  endpoints Vault requires it on. Sealing via API is a denial-of-service trade-off — it stays
  sealed until the process is restarted.
- **Recovery after compromise.** If an operator credential or cloud identity is suspected
  compromised, rotate the cloud identity, rotate recovery keys with `-target=recovery`, rotate
  the root token with `vault operator generate-root`, revoke affected tokens and review audit
  logs ([`operations/audit/`](../audit/README.md)).
- **Backups remain mandatory.** Auto-unseal removes a human step, not the need for encrypted,
  offsite snapshots and tested restores ([`operations/snapshot-restore/`](../snapshot-restore/README.md)).
- **Enterprise boundary.** HSM (PKCS#11) auto-unseal and seal high-availability controls are
  **Vault Enterprise** features; see [HSM auto-unseal](../enterprise/seal-wrap/README.md).
  Nothing in this folder depends on them.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Policies: [`policies/seal-status-reader.hcl`](policies/seal-status-reader.hcl),
  [`policies/seal-operator.hcl`](policies/seal-operator.hcl)
- Config: [`config/vault-awskms.hcl`](config/vault-awskms.hcl),
  [`config/vault-azurekeyvault.hcl`](config/vault-azurekeyvault.hcl),
  [`config/vault-gcpckms.hcl`](config/vault-gcpckms.hcl),
  [`config/aws-iam-policy.json`](config/aws-iam-policy.json)
- Verification: [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling operations topics: [Raft HA](../raft-ha/README.md) · [snapshot and restore](../snapshot-restore/README.md) ·
  [rekey and root tokens](../rekey/README.md) · [audit devices](../audit/README.md) ·
  [hardening](../hardening/README.md) · [incident runbooks](../runbooks/README.md)
- Background: [`vault-core`](../../vault-core/README.md)
- Use cases: [M1.13 auto-unseal with cloud KMS](../../use-cases/mid/M1.13-auto-unseal-cloud-kms.md) ·
  [C1.13 rotate the root token](../../use-cases/common/C1.13-rotate-root-token.md)
- **Vault Enterprise:** [HSM auto-unseal](../enterprise/seal-wrap/README.md)
