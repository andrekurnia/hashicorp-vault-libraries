# upgrades — basic tabletop (dev server, upgrade policies, health and version checks, plan dry run)

This tabletop runs against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.
Nothing here touches a real cluster or performs an actual upgrade.

You will write the two upgrade-related policies, issue short-lived tokens, read the same
health/version evidence you would check before and after a real upgrade, and dry-run the
rolling-upgrade helper. A real upgrade (stop → replace binary → `setcap` → start → unseal, standbys
first and active last) needs an HA cluster and is described in [`../../README.md`](../../README.md)
and [`../../config/upgrade-checklist.md`](../../config/upgrade-checklist.md).

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`), `curl` (used by the helper's HTTP health probe).
- A free local port `8200`. Start from a clean shell:
  ```bash
  unset VAULT_ADDR VAULT_TOKEN
  ```

## Step 1 — start the in-memory dev server

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Export the address and the `Root Token:` printed by the server in a second terminal:

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"      # the dev root token printed by the server
vault version                          # the version this server reports
vault status                           # Sealed: false, Storage: inmem, Version: <current>
```

## Step 2 — write the upgrade policies

```bash
vault policy write upgrade-operator     ../../policies/upgrade-operator.hcl
vault policy write ha-failover-operator ../../policies/ha-failover-operator.hcl
vault policy list
vault policy read upgrade-operator
vault policy read ha-failover-operator
```

`upgrade-operator` is read-only: `sys/health` (read), `sys/seal-status` (read) and
`sys/version-history` (list). `ha-failover-operator` is the only policy in these topics that
grants `sudo` — on `sys/step-down`, which Vault's step-down docs require for planned failovers.

## Step 3 — issue short-lived tokens

```bash
# Upgrade-window token: 1 hour TTL, 4 hour cap.
vault token create -policy=upgrade-operator -ttl=1h -max-ttl=4h \
  -display-name=upgrade-operator -field=token > /tmp/upgrade-operator-token

# Planned-failover token: 10 minutes TTL, 30 minute cap. Issue it only when you actually intend
# to step the active node down; not during an upgrade.
vault token create -policy=ha-failover-operator -ttl=10m -max-ttl=30m \
  -display-name=ha-failover -field=token > /tmp/ha-failover-token

UPGRADE_TOKEN="$(cat /tmp/upgrade-operator-token)"
FAILOVER_TOKEN="$(cat /tmp/ha-failover-token)"
vault token lookup "$UPGRADE_TOKEN" | grep -E 'display_name|policies|ttl|expire_time|renewable'
vault token lookup "$FAILOVER_TOKEN" | grep -E 'display_name|policies|ttl|expire_time|renewable'
```

## Step 4 — read the same evidence you check around a real upgrade

```bash
# Node status: initialized, sealed, version, HA enabled.
VAULT_TOKEN="$UPGRADE_TOKEN" vault status

# Health endpoint: sealed=false, initialized=true, standby state, version.
VAULT_TOKEN="$UPGRADE_TOKEN" vault read sys/health

# Seal status: initialized, sealed, unseal progress, version, seal type.
VAULT_TOKEN="$UPGRADE_TOKEN" vault read sys/seal-status

# Installed version history (LIST /sys/version-history, Vault 1.10+). JSON shows previous_version
# and timestamp_installed per entry.
VAULT_TOKEN="$UPGRADE_TOKEN" vault list sys/version-history
VAULT_TOKEN="$UPGRADE_TOKEN" vault list -format=json sys/version-history
```

Expected shape on a fresh dev server: `sys/health` reports `sealed false`, `initialized true`,
`standby false` and a `version`; `sys/version-history` lists the running version with
`previous_version: null`.

The in-memory dev server uses non-Raft (`inmem`) storage, so the Raft-only checks are not
available here — on a real integrated-storage cluster you would also run:

```bash
# Real cluster only (operator token with raft read access):
vault operator raft list-peers
vault operator members
vault operator raft autopilot state
# Troubleshooting aid for a broken cluster (confirm it exists on your version with -help):
vault operator diagnose -help
```

And a snapshot before touching anything (real cluster only — the in-memory dev server has no Raft
storage; see [`../../config/upgrade-checklist.md`](../../config/upgrade-checklist.md) and
[`../../../snapshot-restore/README.md`](../../../snapshot-restore/README.md)):

```bash
vault operator raft snapshot save pre-upgrade-<DATE>.backup
vault operator raft snapshot inspect pre-upgrade-<DATE>.backup
```

## Step 5 — confirm least privilege for both tokens

```bash
# Read-only upgrade token: can observe, cannot fail over, cannot manage anything.
VAULT_TOKEN="$UPGRADE_TOKEN" vault token capabilities sys/health            # [read]
VAULT_TOKEN="$UPGRADE_TOKEN" vault token capabilities sys/seal-status       # [read]
VAULT_TOKEN="$UPGRADE_TOKEN" vault token capabilities sys/version-history   # [list]
VAULT_TOKEN="$UPGRADE_TOKEN" vault token capabilities sys/step-down         # [deny]
VAULT_TOKEN="$UPGRADE_TOKEN" vault token capabilities sys/policies/acl      # [deny]

# Failover token: only sys/step-down (with sudo, as Vault's docs require); nothing else.
VAULT_TOKEN="$FAILOVER_TOKEN" vault token capabilities sys/step-down        # [sudo update]
VAULT_TOKEN="$FAILOVER_TOKEN" vault token capabilities sys/health           # [deny]
```

Do **not** run `vault operator step-down` as part of this tabletop. On a single dev node there is
no standby to take over, and during a real upgrade step-down is explicitly forbidden — the active
node is stopped gracefully instead.

## Step 6 — dry-run the rolling-upgrade helper

```bash
# Plan only: prints the ordered standby-first / active-last procedure. Changes nothing.
bash ../../config/rolling-upgrade.sh --target-version <TARGET_VERSION>

# Plan + read-only checks against the dev server using the upgrade token.
VAULT_ADDR="$VAULT_ADDR" VAULT_TOKEN="$UPGRADE_TOKEN" \
  bash ../../config/rolling-upgrade.sh --check --target-version <TARGET_VERSION>
```

In `--check` mode expect `[OK] node is initialized`, `[OK] node is unsealed`, `[OK] sys/health
HTTP 200: node is active`, `[OK] raft peers readable` or an `[INFO]` line (non-Raft dev storage),
and `[OK] version history readable`. The script exits `0` when no check failed; it never stops
services, replaces binaries, unseals nodes or calls step-down.

To verify one specific node right after upgrading it (real cluster), point the same helper at
that node's address:

```bash
bash ../../config/rolling-upgrade.sh --check --node-addr https://<NODE>:8200 \
  --target-version <TARGET_VERSION>
```

## Step 7 — verify

Run the read-only checks and compare with the expected `[OK]` lines: [`../../verify.sh`](../../verify.sh).

```bash
# With the root token: every check, including both policies.
VAULT_TOKEN="<ROOT_TOKEN>" bash ../../verify.sh

# With the upgrade token: all node/health/version checks pass; the policy listing check prints
# an informational line because the read-only token may not list policies.
VAULT_TOKEN="$UPGRADE_TOKEN" bash ../../verify.sh
```

`verify.sh` prints `[OK]`/`[FAIL]` per check: initialized + unsealed, policies exist,
`sys/health`, `sys/seal-status`, `sys/version-history`, `vault operator raft list-peers` (or an
informational line), capability probes for `sys/health`, `sys/seal-status`, `sys/version-history`
and `sys/step-down`, and token metadata. It never prints secret values.

## Step 8 — rotate / revoke / tear down

Token rotation by accessor, revoking tokens, deleting policies, snapshot cleanup and the
rollback-by-snapshot procedure are in [`../../rotate-revoke.md`](../../rotate-revoke.md).

```bash
# Quick version with the root token still in VAULT_TOKEN:
vault token revoke "$UPGRADE_TOKEN"
vault token revoke "$FAILOVER_TOKEN"
vault policy delete upgrade-operator
vault policy delete ha-failover-operator
rm -f /tmp/upgrade-operator-token /tmp/ha-failover-token
unset UPGRADE_TOKEN FAILOVER_TOKEN
# Then press Ctrl+C in Terminal 1 to discard the in-memory dev server.
```

## What just happened

- **Two policies, two blast radii:** the upgrade token (1h TTL) can only read health, seal status
  and version history. The failover token (10m TTL) can only call `sys/step-down`, which needs
  `update` + `sudo` per Vault's docs; keeping it separate means the upgrade automation can never
  trigger a failover, and the failover token can never read cluster state.
- **Evidence, not guesses:** `vault status`, `sys/health`, `sys/seal-status`, `sys/version-history`
  (`LIST`, Vault 1.10+), `vault operator raft list-peers`, `vault operator members` and
  `vault operator raft autopilot state` together show each node's version, seal state and cluster
  membership. On a real upgrade you check them after each standby and after the active node.
- **Why no step-down during upgrades:** a graceful stop releases leadership and the HA lock so a
  standby takes over quickly; `step-down` can leave a window with no active node and the HA upgrade
  guide forbids it during the upgrade.
- **Rollback is a snapshot restore:** Vault does not support automatic rollbacks or in-place
  downgrades. Keep the pre-upgrade snapshot (`pre-upgrade-<DATE>.backup`), the previous binary and
  the previous config until the rollback window closes; restoring the snapshot is the documented
  reverse procedure.
- **The dev server only rehearses the checks:** it is in-memory with non-Raft storage, so the
  binary swap, unseal after restart, `setcap cap_ipc_lock=+ep` and Raft snapshot steps happen on
  real nodes following the checklist.
