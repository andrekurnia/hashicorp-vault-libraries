#!/usr/bin/env bash
# operations/raft-ha/verify.sh — read-only checks for the raft-ha example.
# Never prints secret values: only status, peer membership, autopilot settings and
# token capabilities. Never unseals, joins, removes or writes anything.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Seal and HA status =="
status_json="$(vault status -format=json 2>/dev/null || true)"
printf '%s\n' "$status_json" | grep -E '"(initialized|sealed|ha_enabled|version)"' || true
if ! printf '%s\n' "$status_json" | grep -q '"sealed": *false'; then
  echo "[FAIL] node is sealed or unreachable; unseal it before verifying HA state"
  exit 1
fi
echo "[OK] node is unsealed"

echo "== Health endpoint (vault read sys/health) =="
health_json="$(vault read -format=json sys/health 2>/dev/null || true)"
printf '%s\n' "$health_json" | grep -E '"(initialized|sealed|standby|version)"' || true
if printf '%s\n' "$health_json" | grep -q '"standby": *true'; then
  echo "[OK] this node is an unsealed standby (HTTP 429 is expected on standby nodes)"
elif printf '%s\n' "$health_json" | grep -q '"standby": *false'; then
  echo "[OK] this node is the active node"
else
  echo "[FAIL] could not read sys/health (token needs the health-reader policy)"
  exit 1
fi

echo "== Raft peers (vault operator raft list-peers) =="
if peers_table="$(vault operator raft list-peers 2>/dev/null)"; then
  printf '%s\n' "$peers_table"
  peer_count="$(printf '%s\n' "$peers_table" | grep -c 'true' || true)"
  if [ "$peer_count" -ge 3 ]; then
    echo "[OK] $peer_count voting peers reported"
  else
    echo "[FAIL] expected at least 3 voting peers, found $peer_count"
    exit 1
  fi
else
  echo "[FAIL] cannot read sys/storage/raft/configuration (token needs the raft-operator policy)"
  exit 1
fi

echo "== Autopilot configuration =="
if ! vault operator raft autopilot get-config 2>/dev/null; then
  echo "[FAIL] cannot read sys/storage/raft/autopilot/configuration (token needs raft-operator)"
  exit 1
fi

echo "== Autopilot state (selected fields) =="
state_json="$(vault read -format=json sys/storage/raft/autopilot/state 2>/dev/null || true)"
printf '%s\n' "$state_json" | grep -E '"(healthy|failure_tolerance|optimistic_failure_tolerance|voters|non_voters|leader)"' | head -n 10 || true
if printf '%s\n' "$state_json" | grep -q '"healthy": *true'; then
  echo "[OK] autopilot reports the cluster healthy"
else
  echo "[FAIL] autopilot healthy is not true (a voter may be down or autopilot state unreadable)"
  exit 1
fi

echo "== Seal status (selected fields) =="
vault read -format=json sys/seal-status 2>/dev/null \
  | grep -E '"(initialized|sealed|type|n|t|progress)"' || true

echo "== Capability probes for the current token =="
for path in \
  sys/storage/raft/configuration \
  sys/storage/raft/autopilot/configuration \
  sys/storage/raft/autopilot/state \
  sys/storage/raft/remove-peer \
  sys/step-down \
  sys/health \
  sys/seal-status; do
  printf '  %-46s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All raft-ha checks completed."
