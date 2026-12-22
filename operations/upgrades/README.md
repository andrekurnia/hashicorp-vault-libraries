# upgrades — upgrading Vault OSS safely (HA rolling upgrade, checks, rollback by snapshot)

**Edition:** Vault Community Edition (OSS) · **Minimum Vault version:** 1.15+ for the CLI
commands shown; `LIST /sys/version-history` needs Vault 1.10.0+ (version tracking starts at
1.9.0).

`operations/upgrades/` is the operator's guide to moving a Vault OSS cluster from one version to
the next: what to read and back up first, how to roll an HA cluster node by node (standby nodes
first, active node last) without `step-down` during the upgrade, how to verify each node with
`vault status`, `sys/health`, `vault operator raft list-peers`, `vault operator members` and
`sys/version-history`, and what "rollback" really means for Vault (**restore the pre-upgrade
snapshot onto the previous binary** — there is no automatic rollback).

## What it is

Vault supports **in-place upgrades**: you stop the old binary, put the new binary in place, start
it and unseal. Vault runs internal upgrade tasks itself once an upgraded node becomes active.
For an HA cluster using integrated storage the official procedure is a **rolling upgrade**:

1. Upgrade every **standby** node one at a time (graceful shutdown → replace binary → start →
   unseal → verify it is a healthy standby on the new version).
2. Upgrade the **active** node **last**: shut it down gracefully; one of the already-upgraded
   standbys takes over as active and completes the internal upgrade tasks; then bring the last
   node back on the new version as a standby.

What this folder gives you:

| File | Purpose |
|---|---|
| [`policies/upgrade-operator.hcl`](policies/upgrade-operator.hcl) | Read-only policy for upgrade checks: `sys/health`, `sys/seal-status`, `sys/version-history` (`list`). |
| [`policies/ha-failover-operator.hcl`](policies/ha-failover-operator.hcl) | Separate policy for a **planned failover outside the upgrade window**: `sys/step-down` with `update` + `sudo` (the only path in these topics that needs `sudo`, because Vault's CLI docs require it). |
| [`config/upgrade-checklist.md`](config/upgrade-checklist.md) | Phase-by-phase checklist: pre-flight reading, backups, standby-by-standby execution, active node last, post-upgrade verification, rollback decision. |
| [`config/rolling-upgrade.sh`](config/rolling-upgrade.sh) | Dry-run-friendly helper that prints the ordered plan and (with `--check`) runs read-only checks. It never stops services or replaces binaries. |
| [`examples/basic/README.md`](examples/basic/README.md) | Local tabletop on a dev server: policy, token, health/version checks, dry run of the plan. |
| [`verify.sh`](verify.sh) / [`rotate-revoke.md`](rotate-revoke.md) | Read-only checks and token/policy/snapshot cleanup. |

## When to use it / When NOT to use it

**When to use it**

- You are planning a Vault OSS patch or minor upgrade of an HA cluster (integrated storage).
- You need the exact, ordered command list and the read-only checks that prove each node came
  back healthy on the right version.
- You need a rollback plan (restore the pre-upgrade snapshot onto the previous version).
- You are preparing the "compatibility runbook" for an upgrade: release notes, deprecations,
  plugin version pinning, snapshot before/after.

**When NOT to use it**

- Taking and restoring snapshots in depth — see
  [`../snapshot-restore/README.md`](../snapshot-restore/README.md) and
  [`../../use-cases/common/C1.12-raft-snapshot-and-restore.md`](../../use-cases/common/C1.12-raft-snapshot-and-restore.md).
- Cluster layout, quorum and peer management — see [`../raft-ha/README.md`](../raft-ha/README.md).
- Unseal/rekey mechanics or auto-unseal (you must be able to unseal every node after restart) —
  see [`../rekey/README.md`](../rekey/README.md) and [`../auto-unseal/README.md`](../auto-unseal/README.md).
- External plugin binaries and version pins — see [`../plugins/README.md`](../plugins/README.md).
- Something is already broken mid-upgrade — go to [`../runbooks/README.md`](../runbooks/README.md)
  (node loss, lost keys, seal/unseal, storage corruption).

## How it works

```
  BEFORE:   N1 standby @ old     N2 standby @ old     N3 ACTIVE @ old
                          (take snapshot + config backup first)

  STEP 1:   N1 graceful stop (SIGINT/SIGTERM) → replace binary → start → unseal
            N1 standby @ NEW  ───────── verify: vault status (Version, HA Mode standby)

  STEP 2:   N2 graceful stop → replace binary → start → unseal
            N2 standby @ NEW  ───────── verify: vault status (Version, HA Mode standby)

  STEP 3:   N3 (ACTIVE) graceful stop  ──►  N1 or N2 wins the leader lock and becomes
            ACTIVE @ NEW (internal upgrade tasks run here)          ▲
            → replace binary on N3 → start → unseal                 │  no step-down:
            N3 standby @ NEW  ───────── verify: vault status        │  graceful stop releases
                                                                     │  the lock quickly
  AFTER:    all nodes @ NEW, one upgraded standby is ACTIVE ────────┘
            verify: vault status · sys/health · raft list-peers · operator members
                    raft autopilot state · list sys/version-history

  ROLLBACK: stop → previous binary → pre-upgrade snapshot → previous config → start → unseal
```

Key behaviours verified against the official upgrade, HA upgrade, rollback and CLI docs:

- **Standbys first, active last.** A newer node must never fail over to an older active node, so
  the active node is upgraded only after every standby runs the target version. The upgrade is
  not complete until an upgraded standby takes over active duty.
- **No `step-down` during the upgrade.** The HA upgrade guide says explicitly: do **not** attempt
  to issue a step-down at any time during the upgrade process. Shut the active node down
  properly with `SIGINT`/`SIGTERM` instead — a graceful shutdown releases leadership and the HA
  lock so a standby takes over within a very short delay. Killing Vault without releasing the
  lock delays takeover until the lock timeout expires (backend-specific, could be ten seconds or
  more).
- **`vault operator step-down`** is a separate planned-failover command (forces the active node
  to step down and returns after the request is accepted). It requires `update` and `sudo` on
  `sys/step-down`. Because of the locking handoff there may be a period with **no active node**
  during which forwarded requests fail — another reason not to use it mid-upgrade.
- **No true zero-downtime upgrades.** Vault does not support fully zero-downtime upgrades; while
  the active node is down, requests to the cluster fail until a standby acquires leadership.
- **No automatic rollback.** Vault supports in-place upgrades but not automatic rollbacks. The
  documented rollback is: stop Vault, install the previous binary, replace the data store with
  the pre-upgrade snapshot, restore the pre-upgrade configuration, start, verify, unseal, test.
- **`mlock` after replacing the binary.** The procedure reminds you to re-apply the `mlock`
  capability to the new binary (`sudo setcap cap_ipc_lock=+ep $(command -v vault)`); otherwise
  Vault started with `disable_mlock = false` cannot lock memory and fails to start. The
  capability is stored on the binary file itself, so it must be re-applied every time the
  binary is replaced. See [`../hardening/README.md`](../hardening/README.md) for the systemd
  unit and capability setup.
- **Snapshot first.**
  `vault operator raft snapshot save pre-upgrade-<DATE>.backup` takes a consistent snapshot of
  the integrated-storage cluster; `vault operator raft snapshot restore <file>` returns the
  cluster to that state. Vault does not guarantee backwards compatibility of the data store
  between versions — the upgrade may change on-disk formats, which is exactly why rollback goes
  through the snapshot.
- **Test on an isolated copy.** Restore the snapshot into a fully isolated test instance (no
  load balancers, no outbound network to production dependencies), upgrade it there, test auth
  methods, secrets engines and critical workflows before touching production.
- **Version history.** `LIST /sys/version-history` returns the installed versions in
  chronological order plus `timestamp_installed`, `previous_version` and (from 1.11.0)
  `build_date`. Useful evidence that every node really moved versions.
- **Plugin version pinning.** If you run external plugins, register the new plugin version on
  **every node** before the upgrade/reload window and pin the version you intend each mount to
  use, so a node reboot does not silently change plugin runtime behaviour. See
  [`../plugins/README.md`](../plugins/README.md).
- **`vault operator diagnose`** is a troubleshooting aid meant for when Vault is down or
  partially inoperable (it checks storage, seal, HA and more and prints `[success]`, `[warning]`
  and `[failure]` lines). The docs warn it may report false errors/warnings when run on a healthy
  cluster, so do not gate an upgrade on it; confirm it exists on your target version with
  `vault operator diagnose -help`.

## Prerequisites

- **Edition:** Vault OSS (Community Edition) with integrated storage. (HA deployments on other
  storage backends follow the same standby-first order; the CLI checks in this folder target
  integrated storage.)
- **Version:** Vault 1.15+ for the commands shown. `LIST /sys/version-history` requires 1.10.0+;
  `vault operator members` output is documented with Vault 1.11.0 (confirm on your version with
  `vault operator members -help`).
- **Dev server is enough** for the *tabletop* in [`examples/basic/README.md`](examples/basic/README.md):
  writing the policy, issuing a token, reading health/seal-status and version history, and
  dry-running the script. It is **in-memory, local development only**.
- **A real rolling upgrade needs** an HA cluster with integrated storage, the unseal shares (or
  auto-unseal) to unseal each restarted node, root/sudo on each host to replace the binary and
  restart the service, and a snapshot destination. Do not rehearse on production.
- **People:** the upgrade docs ask you to identify and notify enough unseal-key holders to meet
  the unseal threshold after each restart.
- Tools: `vault` CLI, `curl` (optional, used by `rolling-upgrade.sh --check` for `sys/health`).

## Step-by-step walkthrough

Full local tabletop: [`examples/basic/README.md`](examples/basic/README.md). Detailed checklist:
[`config/upgrade-checklist.md`](config/upgrade-checklist.md).

1. **Read before you touch anything:** the release notes for the target version, the change
   tracker (breaking changes, new behaviour, known issues), and the deprecation notices /
   important changes for every major version between current and target.

2. **Write the upgrade policy** and issue a short-lived token (explicit TTLs):

   ```bash
   vault policy write upgrade-operator ./policies/upgrade-operator.hcl
   vault token create -policy=upgrade-operator -ttl=1h -max-ttl=4h \
     -display-name=upgrade-operator -field=token > /tmp/upgrade-operator-token
   ```

   For a planned failover outside the upgrade window only, also write
   `vault policy write ha-failover-operator ./policies/ha-failover-operator.hcl` and issue a
   separate, very short-lived token (e.g. `-ttl=10m`) for it. Never attach it to the upgrade
   automation.

3. **Back up before upgrading** (real cluster; run with an operator token that can take
   snapshots):

   ```bash
   vault operator raft snapshot save pre-upgrade-<DATE>.backup
   vault operator raft snapshot inspect pre-upgrade-<DATE>.backup

   # Back up the configuration directory on every node as well (it is not in the snapshot).
   sudo cp -a /etc/vault.d /etc/vault.d.pre-upgrade-<DATE>
   ```

   Treat the snapshot like a secret: it contains the whole encrypted data store. Store it
   off-host, encrypted, with restricted access, and remove it when your retention window ends.

4. **Dry-run the plan** — the helper prints the ordered steps and never changes anything:

   ```bash
   bash ./config/rolling-upgrade.sh --target-version <TARGET_VERSION>
   bash ./config/rolling-upgrade.sh --target-version <TARGET_VERSION> --check
   ```

   With `--check` it runs read-only checks against `$VAULT_ADDR` (`vault status`, `sys/health`,
   `vault operator raft list-peers`, `vault operator members`, `vault list sys/version-history`
   when the token allows it). Use `--node-addr https://<NODE>:8200` to check one node right
   after you upgrade it.

5. **Upgrade the standby nodes one at a time** (for each standby):

   ```bash
   # On the standby node, as root on the host:
   sudo systemctl stop vault                       # graceful: SIGINT/SIGTERM releases the lock
   # replace /usr/bin/vault with the target-version binary, then re-apply the capability:
   sudo setcap cap_ipc_lock=+ep /usr/bin/vault
   sudo systemctl start vault
   # Unseal with the required shares (or let auto-unseal do it), one key at a time:
   vault operator unseal "<UNSEAL_KEY>"
   ```

   Then verify on that node before moving to the next one:

   ```bash
   vault status                        # Version: <TARGET_VERSION>, HA Mode: standby, Sealed: false
   vault read sys/health               # standby node: use the LB/active address, or standbyok
   vault operator raft list-peers      # the upgraded node is listed, healthy, not leader
   ```

6. **Upgrade the active node last** — same stop → replace → `setcap` → start → unseal sequence.
   During its downtime one of the upgraded standbys takes over as active and runs the internal
   upgrade tasks. Do **not** issue `vault operator step-down` here; the graceful stop is what
   releases leadership. Wait until the node is back as an unsealed standby, then verify the
   cluster:

   ```bash
   vault status                              # active node: Version <TARGET_VERSION>, HA Mode active
   vault read sys/health                     # sealed=false, initialized=true, version=<TARGET_VERSION>
   vault operator raft list-peers            # all nodes present and healthy
   vault operator members                    # every node reports the target version
   vault operator raft autopilot state       # Healthy: true (autopilot state API, Vault 1.7+)
   vault list sys/version-history            # new version recorded with previous_version/timestamp
   ```

7. **If the upgrade goes wrong, roll back by restoring the snapshot** (not by downgrading in
   place): stop the service, install the previous binary, restore
   `pre-upgrade-<DATE>.backup` with `vault operator raft snapshot restore`, restore the previous
   configuration, start, verify `vault status | grep Version`, unseal, test. Details and caveats
   in [`config/upgrade-checklist.md`](config/upgrade-checklist.md).

## Verification

Read-only checks, safe against any cluster or the dev server:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"   # or https://<VAULT_ADDR>
VAULT_TOKEN="$(cat /tmp/upgrade-operator-token)" bash ./verify.sh
```

What `verify.sh` prints (`[OK]` / `[FAIL]`, never secret values):

| Check | Expected output |
|---|---|
| Vault status | `initialized`, `sealed`, `version`, `ha_enabled`; `[OK]` when initialized and unsealed |
| Policy `upgrade-operator` | `[OK] policy upgrade-operator exists` (when the token may list policies) |
| `vault read sys/health` | `sealed=false`, `initialized=true`, `version`, `standby` |
| `vault read sys/seal-status` | `sealed`, `initialized`, `progress`, `version`, `type` |
| `vault list sys/version-history` | installed version list + `timestamp_installed` / `previous_version` |
| `vault operator raft list-peers` | peer list when storage is integrated Raft; skipped otherwise |
| Capability probes | `sys/health` `[read]`, `sys/seal-status` `[read]`, `sys/version-history` `[list]`, `sys/step-down` `[deny]` for the upgrade token |
| Current token metadata | `display_name`, `policies`, `ttl`, `renewable` |

The same information by hand:

```bash
vault status | grep -E 'Version|HA Mode|Sealed'
vault read sys/health | grep -E 'sealed|initialized|standby|version'
vault read sys/seal-status | grep -E 'sealed|initialized|progress|version'
vault list sys/version-history
vault operator raft list-peers
vault operator members
vault operator raft autopilot state
```

Expected shape of `vault list sys/version-history` (JSON shows the details):

```text
Keys
----
1.18.3
1.19.4
```

## Rotation and revocation

Summary — full commands in [`rotate-revoke.md`](rotate-revoke.md):

- **Upgrade token:** re-issue with `vault token create -policy=upgrade-operator -ttl=1h -max-ttl=4h ...`,
  then revoke the old token by accessor (`vault token revoke -accessor "<ACCESSOR>"`). Revoke it
  after the upgrade window closes.
- **Failover token:** issue only for the duration of a planned step-down (`-ttl=10m`) and revoke
  it immediately afterwards.
- **Policies:** update with `vault policy write ...`; delete when no token uses them
  (`vault policy delete upgrade-operator ha-failover-operator`).
- **Snapshots:** rotate/expire like any backup: encrypted at rest, restricted access, retained
  for your rollback window (for example until the next successful upgrade + N days), then
  securely deleted.
- **Old binaries:** keep the previous Vault binary and config backup until the rollback window
  closes, then remove them so nobody starts an old version by accident.
- **Rollback is a rotation-equivalent event:** restoring a snapshot moves all leases, tokens and
  secrets back in time; expect credentials issued after the snapshot to be unknown to the
  restored cluster and rotate anything sensitive issued in between.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `vault status` after restart still shows the old `Version` | The service started the old binary (wrong path, package manager restored it, or the process was never restarted) | Check `ExecStart` in the unit, `command -v vault`, `vault version`; replace the binary again and restart. |
| Upgraded node fails to start with an `mlock` / `CAP_IPC_LOCK` error | `setcap cap_ipc_lock=+ep` was not re-applied to the new binary (capabilities are per-file) | `sudo setcap cap_ipc_lock=+ep $(command -v vault)` then `sudo systemctl start vault`. |
| Node starts but stays sealed | Needs the unseal threshold after every restart (or auto-unseal is not reachable) | `vault operator unseal "<UNSEAL_KEY>"` for enough shares; check auto-unseal connectivity. |
| No active node for some time after stopping the old active | Normal handoff: leadership moves only after the old active releases the lock and a standby acquires it | Wait for takeover; make sure you used `SIGINT`/`SIGTERM` (not `kill -9`), then check `vault operator raft list-peers` and quorum. |
| Short burst of 503/timeouts after `vault operator step-down` | Documented: there may be a period with no active node while the lock transfers | Expected for step-down; wait for the new active. Do not use step-down during an upgrade — stop the active node gracefully instead. |
| `vault list sys/version-history` returns `unsupported path` | Endpoint added in Vault 1.10.0 (tracking starts at 1.9.0) | Upgrade to 1.10+ or rely on `vault status` / `vault operator members` for version checks. |
| Reinstalling the old binary on the upgraded data fails or behaves oddly | Vault does not support in-place rollback; data-store formats may have changed | Restore the pre-upgrade snapshot with the previous binary and previous config (see rollback steps). |
| `vault operator diagnose` reports warnings on a healthy cluster | The command is intended for down/partially inoperable clusters and may report false positives proactively | Use it only when troubleshooting; do not gate upgrades on its output. Confirm availability with `vault operator diagnose -help` on your version. |
| External plugin misbehaves only on some nodes after upgrade | Plugin artifact missing on a node, or an unpinned plugin version was picked up | Register the same plugin version and artifact on every node, pin the version, reload the plugin — see [`../plugins/README.md`](../plugins/README.md). |
| Snapshot restore accepts the file but the cluster still serves old state | `vault operator raft snapshot restore` exits once the snapshot is validated and accepted; the restore itself continues in the background | Wait for `post-unseal setup complete` / `vault is unsealed` in the server logs before resuming operations. |

## Security notes

- **Least privilege:** `upgrade-operator` is strictly read-only (`sys/health`, `sys/seal-status`,
  `sys/version-history`). The `sudo` grant lives only in the separate `ha-failover-operator`
  policy (`sys/step-down`), matches the capability the Vault CLI docs require for step-down, is
  explained in the comment directly above the path block, and should be issued as a 10-minute
  token only when a planned failover is actually happening.
- **No root token needed:** none of the upgrade checks require root. `vault operator raft snapshot
  save` and `restore` need a token with snapshot permissions — use a dedicated short-lived
  operator token, never the root token.
- **Snapshots are crown jewels:** a snapshot contains the entire encrypted data store and key
  material in barrier-protected form. Encrypt it at rest, restrict who can read it, ship it
  off-host, and delete it when the rollback window ends. Do not commit snapshots to a repository.
- **Unseal shares:** never stored in scripts, environment files or the repository. Notify share
  holders before the window; each share is entered interactively against the node being unsealed.
- **Verify the binary:** download from the official release channel and verify the checksum /
  signature before installing; keep the previous binary in a root-only location for rollback.
- **Short TTLs:** upgrade tokens 1h TTL / 4h max; failover tokens ~10m; revoke by accessor when
  the window closes.
- **Expect a brief outage:** Vault does not support true zero-downtime upgrades; schedule the
  active-node restart in a maintenance window and tell clients to retry with backoff.
- **Enterprise:** automated upgrade orchestration and redundancy-zone aware rollouts are
  Enterprise capabilities layered on autopilot; OSS autopilot provides server stabilization and
  dead-server cleanup. Pointer: [`../enterprise/namespaces/README.md`](../enterprise/namespaces/README.md).

## Related

- [`examples/basic/README.md`](examples/basic/README.md) — local tabletop with policy, token and dry run.
- [`verify.sh`](verify.sh) — read-only post-upgrade checks.
- [`rotate-revoke.md`](rotate-revoke.md) — token rotation, snapshot and artefact cleanup.
- [`policies/upgrade-operator.hcl`](policies/upgrade-operator.hcl) and
  [`policies/ha-failover-operator.hcl`](policies/ha-failover-operator.hcl).
- [`config/upgrade-checklist.md`](config/upgrade-checklist.md) — the printable checklist.
- [`config/rolling-upgrade.sh`](config/rolling-upgrade.sh) — dry-run-friendly plan and checks.
- [`../snapshot-restore/README.md`](../snapshot-restore/README.md) — snapshot save/inspect/restore in depth.
- [`../raft-ha/README.md`](../raft-ha/README.md) — HA cluster, peers, quorum, autopilot.
- [`../plugins/README.md`](../plugins/README.md) — plugin version pinning across upgrades.
- [`../rekey/README.md`](../rekey/README.md) and [`../auto-unseal/README.md`](../auto-unseal/README.md) — unseal after restart.
- [`../runbooks/README.md`](../runbooks/README.md) — node loss, lost keys, storage corruption.
- [`../telemetry/README.md`](../telemetry/README.md) — watch versions and health via metrics.
- [`../../use-cases/heavy/H1.7-upgrade-compatibility-runbook.md`](../../use-cases/heavy/H1.7-upgrade-compatibility-runbook.md) — use case: upgrade and compatibility runbook.
- [`../../use-cases/common/C1.12-raft-snapshot-and-restore.md`](../../use-cases/common/C1.12-raft-snapshot-and-restore.md) — use case: snapshot and restore.
- [`../../vault-core/README.md`](../../vault-core/README.md) — core concepts and `vault.hcl` anatomy.
