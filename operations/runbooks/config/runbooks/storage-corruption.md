# Runbook: storage corruption or data loss (restore from snapshot)

Severity guide: **SEV1** — data is unavailable or inconsistent, or a restore is required.

All values are placeholders (`<SNAPSHOT_FILE>`, `<VAULT_ADDR>`, `<NODE_ID>`). Snapshot files
contain the entire Vault state: handle them like the cluster itself, keep them encrypted and
off-host, and never attach them to tickets.

## Triggers

- Vault fails to start with Raft/storage integrity errors, or the data directory is lost or
  corrupted.
- Data is unexpectedly missing or inconsistent after a failed upgrade, bad automation or operator
  error.
- Quorum has been permanently lost and the nodes cannot be recovered.
- A scheduled restore drill (see
  [`../../../../use-cases/heavy/H1.2-backup-restore-dr-drill.md`](../../../../use-cases/heavy/H1.2-backup-restore-dr-drill.md)).

## Diagnosis

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
vault status
vault operator raft list-peers
journalctl -u vault -n 200 --no-pager
```

- Identify the latest known-good snapshot and when it was taken (this defines your recovery point
  and therefore the data-loss window).
- Inspect the snapshot file **before** restoring anything:

  ```bash
  vault operator raft snapshot inspect <SNAPSHOT_FILE>
  ```

  Confirm it is readable and record its metadata and checksum.
- Confirm whether the existing cluster still has quorum:
  - **Quorum intact, cluster functional:** the snapshot can be restored into the existing cluster
    with `vault operator raft snapshot restore` (run against the active node).
  - **Quorum lost or storage unrecoverable:** the existing cluster cannot accept the restore;
    initialize a new cluster and restore the snapshot into it.
- Preserve evidence: copy the current (corrupt) data directory and journal aside before wiping
  anything.

## Decision points

| Situation | Decision |
| --- | --- |
| Cluster healthy but data corrupted by a bad write | Restore the newest snapshot that predates the bad write into the existing cluster; accept the data-loss window |
| Cluster cannot reach quorum | Build a new cluster (same or newer supported Vault version), restore the snapshot there, repoint clients |
| Corrupt state is newer than the snapshot | Do not restore without accepting the lost changes; capture the corrupt data first |
| Auto-unseal cluster | KMS seal configuration is **not** stored in the snapshot; configure the seal stanza on the new cluster before unsealing |

## Mitigation

### Option A — restore into the existing cluster (quorum intact)

```bash
vault operator raft snapshot restore <SNAPSHOT_FILE>
```

Important behaviour from the official command documentation:

- `snapshot restore` exits as soon as Vault validates and accepts the snapshot file — **not** when
  the restore is complete. Do not resume regular operations until the server logs show the
  post-unseal setup completing and the vault is unsealed:

  ```bash
  journalctl -u vault -f
  ```

- Run the command against the active node; the snapshot is applied to the cluster.
- After the restore completes, nodes that need it must be unsealed again as usual (Shamir shares
  or auto-unseal).

### Option B — restore into a new cluster (quorum lost or storage gone)

1. Provision new node(s) with fresh, empty `/vault/data` and the same (or newer supported)
   Vault version; use new node IDs.
2. Configure the hardened config (TLS listener, `cluster_address`, storage path) and start Vault;
   if the old cluster used auto-unseal, configure the same seal stanza and confirm KMS access.
3. Initialize the new cluster (`vault operator init` for Shamir) or let auto-unseal bring it up,
   and unseal it.
4. Restore the snapshot into the new cluster with `vault operator raft snapshot restore
   <SNAPSHOT_FILE>` and wait for the restore to complete in the logs as in Option A.
5. Re-establish what lives outside Vault: DNS / load-balancer target, client configuration
   (`VAULT_ADDR`), monitoring, and any external integrations or credential backends configured
   with addresses of the old cluster.
6. Keep the old cluster stopped and isolated until the incident is closed.

If the new cluster has multiple nodes, join them after the restore (or join first, then restore);
either way confirm `vault operator raft list-peers` shows the expected voter set when finished.

## Verification

```bash
vault status
vault operator raft list-peers
vault secrets list
vault audit list
vault read sys/health
```

- Server logs show the post-unseal setup complete and the vault unsealed; requests are served
  again (no 503 / standby-only responses).
- Expected mounts, auth methods, policies and audit devices are present.
- A scoped, short-lived token logs in or reads a known non-sensitive path.
- Data matches the snapshot's point in time; document anything written after the snapshot that
  was lost.
- Take a new snapshot once healthy and store it off-host.

## Communication and evidence

- Announce the recovery point (snapshot timestamp) and the resulting data-loss window to owners
  of affected applications.
- Record: snapshot filename and checksum, source and destination cluster, start and completion
  times (from the logs), and the version of Vault used for the restore.
- Keep the corrupt data copy, journal logs and the incident timeline.
- Schedule a follow-up: verify backup schedule, off-host copy, restore drill cadence and alerting
  on snapshot age.
