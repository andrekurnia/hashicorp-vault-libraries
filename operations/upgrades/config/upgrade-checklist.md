# Vault OSS upgrade checklist (HA, integrated storage)

Printable phase-by-phase checklist for a rolling upgrade of a Vault Community Edition HA
cluster. Read it top to bottom once before the window, then work through it with the boxes.

**Golden rules**

- Standby nodes first, **one at a time**; the active node **last**.
- Do **not** run `vault operator step-down` at any point during the upgrade. Stop the active
  node gracefully (`SIGINT`/`SIGTERM`); a standby then takes over.
- Never let a newer node fail over to an older active node.
- Take a snapshot **before** changing anything. Rollback = previous binary + pre-upgrade
  snapshot, not an in-place downgrade.
- Re-apply the `mlock` capability to the new binary (`setcap cap_ipc_lock=+ep`).

Placeholders used below: `<DATE>` (e.g. `2026-01-15`), `<TARGET_VERSION>`, `<UNSEAL_KEY>`,
`<NODE_1>`/`<NODE_2>`/`<NODE_3>` (standbys, then active), `<OLD_VERSION>`.

---

## Phase 0 — Pre-flight (days before the window)

- [ ] Target version chosen: `<TARGET_VERSION>` (previous: `<OLD_VERSION>`). Note the exact
      release and build.
- [ ] Read the **release notes** for `<TARGET_VERSION>` (new features, bug fixes, known issues).
- [ ] Read the **change tracker** for breaking changes and new behaviour between `<OLD_VERSION>`
      and `<TARGET_VERSION>`.
- [ ] Read the **deprecation notices** and the "important changes" notes for every major version
      in between; make a plan for anything you still use.
- [ ] Review API deprecations against your integrations: run `vault path-help` or the OpenAPI
      listing for the endpoints you call, and confirm no client depends on a deprecated field or
      path.
- [ ] Inventory external plugins: for each one, confirm a version compatible with
      `<TARGET_VERSION>` exists. Register the new plugin version on **every** node before the
      upgrade window and pin the versions mounts should use (see `../plugins/README.md`).
- [ ] Identify and notify enough **unseal-key holders** to meet the unseal threshold after every
      restart (or confirm auto-unseal is healthy and reachable from every node).
- [ ] Restore the latest snapshot into a **fully isolated** test instance (no load balancer, no
      outbound access to production dependencies), upgrade it there, and test authentication
      methods, secrets engines and critical workflows.
- [ ] Record the starting state for later comparison:

      vault status
      vault operator raft list-peers
      vault operator members
      vault operator raft autopilot state
      vault list sys/version-history

- [ ] Maintenance window agreed and communicated: Vault does not support fully zero-downtime
      upgrades, so clients should expect brief errors while the active node restarts and retry
      with backoff.
- [ ] Previous Vault binary and unit file staged in a root-only location on every node.

## Phase 1 — Backup (start of the window)

- [ ] Take a snapshot from the active node with an operator token (short TTL, not root):

      vault operator raft snapshot save pre-upgrade-<DATE>.backup
      vault operator raft snapshot inspect pre-upgrade-<DATE>.backup

- [ ] Copy `pre-upgrade-<DATE>.backup` off-host, encrypted, access-restricted. Record its
      checksum and location. (It contains the whole encrypted data store — treat it as a secret.)
- [ ] Back up configuration on every node: `sudo cp -a /etc/vault.d /etc/vault.d.pre-upgrade-<DATE>`
- [ ] Record the current binary checksum and capability: `sha256sum $(command -v vault)` and
      `getcap $(command -v vault)`.
- [ ] Verify the target-version binary checksum/signature matches the official release.
- [ ] Keep your upgrade token (policy `upgrade-operator`, e.g. 1h TTL) exported as a file:
      `/tmp/upgrade-operator-token`. Do not use the root token.

## Phase 2 — Standby nodes, one at a time

Repeat for each standby node `<NODE_n>`:

- [ ] Confirm the node to upgrade is a **standby**: `vault status` shows `HA Mode: standby` (run
      against that node's address).
- [ ] Confirm the remaining nodes still have quorum (`vault operator raft list-peers`).
- [ ] **Stop Vault gracefully** on `<NODE_n>`:
      `sudo systemctl stop vault` (systemd sends SIGTERM; a graceful stop releases leadership and
      the HA lock). Never `kill -9`.
- [ ] Replace the binary: install `<TARGET_VERSION>` at the path used by the unit
      (`command -v vault`, usually `/usr/bin/vault`).
- [ ] Re-apply the `mlock` capability: `sudo setcap cap_ipc_lock=+ep $(command -v vault)`
- [ ] Start Vault: `sudo systemctl start vault`
- [ ] Unseal (enough shares, or auto-unseal): `vault operator unseal "<UNSEAL_KEY>"` until
      `Sealed: false`.
- [ ] Verify the node:
      `vault status` → `Version: <TARGET_VERSION>`, `HA Mode: standby`, `Sealed: false`.
- [ ] Review the node's logs for startup/unseal errors and plugin loading problems.
- [ ] Record the node as upgraded before starting the next standby.

Do not continue to the active node until **all** standbys are upgraded and healthy.

## Phase 3 — Active node last

- [ ] All standby nodes verified on `<TARGET_VERSION>` and unsealed.
- [ ] **Stop the active node gracefully** (`sudo systemctl stop vault`). Do **not** call
      `vault operator step-down`. One of the upgraded standbys acquires leadership and becomes
      active on `<TARGET_VERSION>`; internal upgrade tasks run after that takeover.
- [ ] Wait and confirm a new active exists (from another host or through the load balancer):
      `vault status` → one node reports `HA Mode: active`, `Version: <TARGET_VERSION>`.
- [ ] Replace the binary on the former active node and re-apply the capability:
      `sudo setcap cap_ipc_lock=+ep $(command -v vault)`
- [ ] Start Vault: `sudo systemctl start vault`
- [ ] Unseal it: `vault operator unseal "<UNSEAL_KEY>"` until `Sealed: false` (it comes back as
      a standby).
- [ ] Verify: `vault status` → `Version: <TARGET_VERSION>`, `HA Mode: standby`, `Sealed: false`.
- [ ] Review logs for successful startup, unseal and completion of internal upgrade tasks.

## Phase 4 — Post-upgrade verification

- [ ] `vault status` — every node: `<TARGET_VERSION>`, unsealed; exactly one active.
- [ ] `vault read sys/health` — `initialized=true`, `sealed=false`, `version=<TARGET_VERSION>`.
- [ ] `vault operator raft list-peers` — all peers present, healthy, one leader.
- [ ] `vault operator members` — all nodes report `<TARGET_VERSION>` (the Upgrade Version /
      Redundancy Zone columns are Enterprise-only fields; ignore them on OSS).
- [ ] `vault operator raft autopilot state` — `Healthy: true`.
- [ ] `vault list sys/version-history` — `<TARGET_VERSION>` recorded, with
      `previous_version: <OLD_VERSION>` and a fresh `timestamp_installed` (Vault 1.10+).
- [ ] Smoke tests through the load balancer: log in with each auth method, read one secret,
      issue and revoke one dynamic credential, render a template from an agent.
- [ ] If external plugins were upgraded: reload them and confirm each mount reports the pinned
      version (`vault plugin list -detailed`, `vault secrets list -detailed`).
- [ ] Watch dashboards/alerts (latency, active node, leases, audit failures) for the agreed
      soak period — see `../telemetry/README.md`.
- [ ] Run `bash verify.sh` with the upgrade token for a read-only summary.

## Phase 5 — Rollback decision (only if verification fails)

Vault has **no automatic rollback**; in-place downgrade is not supported. Rollback means
restoring the pre-upgrade snapshot onto the previous binary.

- [ ] Decide quickly and explicitly: fix forward (if a known fix exists) or roll back.
- [ ] Stop Vault on **all** nodes.
- [ ] Install `<OLD_VERSION>` over the existing binary on every node and re-apply
      `sudo setcap cap_ipc_lock=+ep $(command -v vault)`.
- [ ] Restore the pre-upgrade configuration from `/etc/vault.d.pre-upgrade-<DATE>`.
- [ ] On the first node started, restore the snapshot:
      `vault operator raft snapshot restore pre-upgrade-<DATE>.backup`
      (the command returns once the snapshot is accepted; the restore continues in the
      background — wait for `post-unseal setup complete` and `vault is unsealed` in the logs
      before resuming operations).
- [ ] Unseal, verify `vault status | grep Version` shows `<OLD_VERSION>`, then bring the other
      nodes back on `<OLD_VERSION>`.
- [ ] Test: logins, secret reads, one dynamic credential.
- [ ] Rotate anything issued between the snapshot and the rollback: credentials and data written
      after the snapshot no longer exist, and leases/tokens created since then are unknown to the
      restored cluster.

## Phase 6 — Close-out

- [ ] Communicate completion (or rollback) to stakeholders and unseal-key holders.
- [ ] Revoke the upgrade token by accessor (`vault token revoke -accessor "<ACCESSOR>"`); revoke
      any failover token if one was issued.
- [ ] Delete policies you no longer need (`vault policy delete upgrade-operator`), or keep them
      staged for the next upgrade and re-issue tokens as needed.
- [ ] Retain `pre-upgrade-<DATE>.backup`, the previous binary and config backup until the
      rollback window closes (for example next successful upgrade + N days), then remove them
      securely.
- [ ] Update the change calendar and record the versions now running for the next upgrade.
