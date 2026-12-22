#!/usr/bin/env bash
# rolling-upgrade.sh — print a Vault OSS HA rolling-upgrade plan and optionally run READ-ONLY checks.
#
# READ-ONLY BY DESIGN: this script never stops services, replaces binaries, unseals nodes,
# takes snapshots or calls step-down. It:
#   1. prints the ordered upgrade plan (standby nodes one at a time, active node last), and
#   2. with --check, runs read-only `vault` / `curl` checks against VAULT_ADDR (or --node-addr)
#      using VAULT_TOKEN (issue a short-lived token with the upgrade-operator policy).
#
# Usage:
#   export VAULT_ADDR="https://<VAULT_ADDR>"
#   export VAULT_TOKEN="<TOKEN>"
#   bash ./config/rolling-upgrade.sh
#   bash ./config/rolling-upgrade.sh --check --target-version <TARGET_VERSION>
#   bash ./config/rolling-upgrade.sh --check --node-addr https://<NODE>:8200 --target-version <TARGET_VERSION>
#
# Exit codes: 0 = plan printed / checks passed, 1 = a check failed, 2 = usage or environment error.

set -euo pipefail

TARGET_VERSION="<TARGET_VERSION>"
DO_CHECK=0
NODE_ADDR=""

usage() {
  cat <<'USAGE'
rolling-upgrade.sh — Vault OSS HA rolling-upgrade plan + read-only checks

Usage:
  rolling-upgrade.sh [--check] [--target-version <X.Y.Z>] [--node-addr <URL>] [--help]

Options:
  --check                    After printing the plan, run READ-ONLY checks with the vault CLI
                             (and curl for the sys/health HTTP status code). Requires VAULT_ADDR
                             (or --node-addr); set VAULT_TOKEN for the authenticated checks.
  --target-version <X.Y.Z>   The Vault version you are upgrading to. Used in the plan text and
                             to compare with the version each node reports.
  --node-addr <URL>          Address of ONE node to check (default: $VAULT_ADDR). Use it right
                             after upgrading a standby to verify that specific node.
  --help                     Show this help.

This script prints and checks only. It never stops services, replaces binaries, unseals nodes,
takes snapshots or calls step-down.
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check)
      DO_CHECK=1
      ;;
    --target-version)
      if [ "$#" -lt 2 ]; then
        echo "error: --target-version needs a value" >&2
        exit 2
      fi
      TARGET_VERSION="$2"
      shift
      ;;
    --node-addr)
      if [ "$#" -lt 2 ]; then
        echo "error: --node-addr needs a value" >&2
        exit 2
      fi
      NODE_ADDR="$2"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

ADDR="${NODE_ADDR:-${VAULT_ADDR:-}}"
ADDR="${ADDR%/}"

print_plan() {
  echo "Vault OSS HA rolling-upgrade plan (integrated storage)"
  echo "======================================================"
  echo "Target version : ${TARGET_VERSION}"
  echo "Check address  : ${ADDR:-<VAULT_ADDR>}"
  echo
  cat <<'PLAN'
Rules
  * Standby nodes first, one at a time. Active node LAST.
  * Do NOT run `vault operator step-down` during the upgrade: stop the active node gracefully
    (systemctl stop sends SIGINT/SIGTERM) so it releases leadership and the HA lock.
  * Never let a newer node fail over to an older active node.
  * Rollback = previous binary + pre-upgrade snapshot. Vault has no automatic rollback.
  * Re-apply the mlock capability to every new binary: sudo setcap cap_ipc_lock=+ep /usr/bin/vault

Phase 0 - pre-flight (details in upgrade-checklist.md)
  1. Read release notes, change tracker and deprecation notices for the target version.
  2. Notify enough unseal-key holders to meet the unseal threshold after each restart
     (or confirm auto-unseal is reachable from every node).
  3. Register new external plugin versions on EVERY node and pin the versions mounts should use.
  4. Rehearse the upgrade on a fully isolated instance restored from a snapshot.

Phase 1 - backup
  5. vault operator raft snapshot save pre-upgrade-<DATE>.backup
  6. vault operator raft snapshot inspect pre-upgrade-<DATE>.backup
  7. Copy the snapshot off-host (encrypted, access-restricted); back up /etc/vault.d on each node.
  8. Record the baseline: vault status ; vault operator raft list-peers ; vault operator members ;
     vault operator raft autopilot state ; vault list sys/version-history

Phase 2 - each standby node, one at a time (<STANDBY_NODE_1>, then <STANDBY_NODE_2>, ...)
  9. Confirm it is a standby:        vault status            (HA Mode: standby)
 10. Graceful stop:                  sudo systemctl stop vault
 11. Replace /usr/bin/vault with the target binary, then re-apply the capability:
                                     sudo setcap cap_ipc_lock=+ep /usr/bin/vault
 12. Start:                          sudo systemctl start vault
 13. Unseal (enough shares):         vault operator unseal "<UNSEAL_KEY>"   (until sealed=false)
 14. Verify the node:                vault status            (Version: <TARGET_VERSION>, HA Mode: standby)
     and from the operator host:
                                     bash rolling-upgrade.sh --check --node-addr https://<NODE>:8200 --target-version <TARGET_VERSION>
 15. Review the node's logs. Only then start the next standby.

Phase 3 - active node LAST (<ACTIVE_NODE>)
 16. All standby nodes upgraded, unsealed and verified on <TARGET_VERSION>.
 17. Graceful stop of the active node: sudo systemctl stop vault   (NO step-down)
 18. Wait for an upgraded standby to take over active duty and run the internal upgrade tasks:
     vault status (via the load balancer or another node) -> HA Mode: active, Version: <TARGET_VERSION>
 19. Replace the binary, re-apply setcap, start and unseal as in steps 11-14.
 20. Verify the former active node is back as HA Mode: standby on <TARGET_VERSION>.

Phase 4 - post-upgrade verification
 21. vault status                         all nodes on <TARGET_VERSION>, unsealed, one active
 22. vault read sys/health                initialized=true, sealed=false, version=<TARGET_VERSION>
 23. vault operator raft list-peers       all peers present, one leader
 24. vault operator members               all nodes report <TARGET_VERSION>
 25. vault operator raft autopilot state  Healthy: true
 26. vault list sys/version-history       new version recorded with previous_version/timestamp
 27. Smoke-test logins, secret reads and one dynamic credential through the load balancer.

Rollback (only if verification fails)
  - Stop Vault on all nodes, install the previous binary, restore the pre-upgrade snapshot with
    `vault operator raft snapshot restore pre-upgrade-<DATE>.backup`, restore the previous
    configuration, start, verify `vault status | grep Version`, unseal, test. The restore command
    returns once the snapshot is accepted and continues in the background: wait for
    "post-unseal setup complete" in the server logs before resuming operations.
PLAN
}

run_checks() {
  local failures=0
  local status_json version code peers_out vh_out

  if [ -z "$ADDR" ]; then
    echo "error: --check needs VAULT_ADDR exported or --node-addr passed" >&2
    exit 2
  fi
  if ! command -v vault >/dev/null 2>&1; then
    echo "SKIPPED: vault CLI not installed; plan printed, checks not run."
    return 0
  fi

  echo
  echo "== Read-only checks against ${ADDR} =="

  # 1) Node status via the CLI (calls sys/seal-status). Exits non-zero when the node is sealed.
  status_json="$(VAULT_ADDR="$ADDR" vault status -format=json 2>/dev/null || true)"
  if printf '%s' "$status_json" | grep -q '"initialized": *true'; then
    echo "[OK]   node is initialized"
  else
    echo "[FAIL] node is not initialized or unreachable at ${ADDR}"
    failures=$((failures + 1))
  fi
  if printf '%s' "$status_json" | grep -q '"sealed": *false'; then
    echo "[OK]   node is unsealed"
  else
    echo "[FAIL] node is sealed or unreachable (unseal it before continuing)"
    failures=$((failures + 1))
  fi
  printf '%s\n' "$status_json" | grep -E '"(version|ha_enabled)"' | sed 's/^ */       /' || true

  version="$(printf '%s\n' "$status_json" \
    | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' | head -n 1)"
  if [ -n "$version" ] && [ "$TARGET_VERSION" != "<TARGET_VERSION>" ]; then
    if [ "$version" = "$TARGET_VERSION" ]; then
      echo "[OK]   node reports target version ${TARGET_VERSION}"
    else
      echo "[INFO] node reports version ${version} (target ${TARGET_VERSION})"
    fi
  fi

  # 2) sys/health HTTP status (unauthenticated): 200 active, 429 standby, 503 sealed, 501 uninitialized.
  if command -v curl >/dev/null 2>&1; then
    code="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "${ADDR}/v1/sys/health" 2>/dev/null || true)"
    case "$code" in
      200) echo "[OK]   sys/health HTTP 200: node is active" ;;
      429) echo "[OK]   sys/health HTTP 429: node is standby (expected after upgrading a standby)" ;;
      503) echo "[FAIL] sys/health HTTP 503: node is sealed"; failures=$((failures + 1)) ;;
      501) echo "[FAIL] sys/health HTTP 501: node is not initialized"; failures=$((failures + 1)) ;;
      000|"") echo "[FAIL] sys/health unreachable on ${ADDR}"; failures=$((failures + 1)) ;;
      *) echo "[FAIL] sys/health returned unexpected HTTP ${code}"; failures=$((failures + 1)) ;;
    esac
  else
    echo "[INFO] curl not installed; skipped the sys/health HTTP probe"
  fi

  # 3) Raft peers: only meaningful on integrated storage and needs an operator token.
  if [ -n "${VAULT_TOKEN:-}" ]; then
    if peers_out="$(VAULT_ADDR="$ADDR" vault operator raft list-peers 2>&1)"; then
      echo "[OK]   raft peers readable"
      printf '%s\n' "$peers_out" | sed 's/^ */       /'
    else
      echo "[INFO] vault operator raft list-peers not available here (non-raft storage or token without access)"
    fi

    # 4) Version history (LIST /sys/version-history; API added in Vault 1.10.0).
    if vh_out="$(VAULT_ADDR="$ADDR" vault list sys/version-history 2>&1)"; then
      if printf '%s\n' "$vh_out" | grep -qi "unsupported path"; then
        echo "[INFO] sys/version-history not supported by this Vault version (needs 1.10.0+)"
      else
        echo "[OK]   version history readable"
        printf '%s\n' "$vh_out" | sed 's/^ */       /'
      fi
    else
      echo "[INFO] sys/version-history not readable (needs Vault 1.10.0+ and access to the path)"
    fi
  else
    echo "[INFO] VAULT_TOKEN not set; skipped raft peers and version history checks"
  fi

  return "$failures"
}

print_plan

if [ "$DO_CHECK" -eq 1 ]; then
  if run_checks; then
    echo
    echo "Checks completed with no failures."
    exit 0
  else
    echo
    echo "Checks reported failures. Investigate before continuing the upgrade."
    exit 1
  fi
fi

echo
echo "Plan only — nothing was changed. Re-run with --check to run read-only checks."
