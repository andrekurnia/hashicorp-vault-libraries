#!/usr/bin/env bash
# performance-replication/verify.sh — read-only checks for the performance-replication example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi
# Vault Enterprise performance replication: every check below is a GET/read or
# a capability probe. No write, promote, demote, token, or key command is run.
# Run once with VAULT_ADDR pointing at each cluster.

echo "== Health and version =="
vault status -format=json | grep -E '"(initialized|sealed|version|cluster_name)"' || true

echo "== License feature check (needs VAULT_TOKEN) =="
if [ -n "${VAULT_TOKEN:-}" ]; then
  if vault read -format=json sys/license/status 2>/dev/null | grep -q '"Performance Replication"'; then
    echo "[OK] license lists Performance Replication"
  else
    echo "[WARN] could not confirm Performance Replication in license features (token may lack access)"
  fi
else
  echo "[SKIP] VAULT_TOKEN not set; skipping authenticated license check"
fi

echo "== Performance replication status (unauthenticated read) =="
STATUS_JSON="$(vault read -format=json sys/replication/performance/status 2>/dev/null || true)"
if [ -z "$STATUS_JSON" ] || ! printf '%s\n' "$STATUS_JSON" | grep -q '"mode"'; then
  echo "[FAIL] performance replication is not enabled on this cluster (no mode field)"
  exit 1
fi

# Print only status fields; never tokens, wrapping tokens, or keys.
printf '%s\n' "$STATUS_JSON" \
  | grep -E '"(mode|state|connection_state|connection_status|last_performance_wal|last_remote_wal|known_secondaries|known_primary_cluster_addrs|secondary_id|primary_cluster_addr|corrupted_merkle_tree)"' \
  || true

MODE="$(printf '%s\n' "$STATUS_JSON" | sed -n 's/.*"mode"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
STATE="$(printf '%s\n' "$STATUS_JSON" | sed -n 's/.*"state"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
CONN_STATE="$(printf '%s\n' "$STATUS_JSON" | sed -n 's/.*"connection_state"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"

case "$MODE" in
  primary)
    echo "[OK] cluster is a performance primary (state: ${STATE:-unknown})"
    if printf '%s\n' "$STATUS_JSON" | grep -q '"known_secondaries"'; then
      echo "[OK] known_secondaries field present"
    else
      echo "[WARN] no known_secondaries yet; no secondary has registered"
    fi
    ;;
  secondary)
    echo "[OK] cluster is a performance secondary (state: ${STATE:-unknown})"
    if [ "${STATE:-}" = "stream-wals" ] && [ "${CONN_STATE:-}" = "ready" ]; then
      echo "[OK] secondary is streaming WALs and connection_state is ready"
    else
      echo "[WARN] secondary is not fully caught up yet (state=${STATE:-unknown}, connection_state=${CONN_STATE:-unknown})"
    fi
    ;;
  *)
    echo "[WARN] unexpected performance mode: ${MODE:-empty}"
    ;;
esac

echo "== Combined replication status (DR + performance) =="
vault read -format=json sys/replication/status 2>/dev/null \
  | grep -E '"(mode|state|connection_state)"' || true

if [ -n "${VAULT_TOKEN:-}" ]; then
  echo "== Capability probe for current token (informational) =="
  for path in \
    sys/replication/performance/status \
    sys/replication/performance/primary/secondary-token \
    sys/replication/performance/secondary/promote
  do
    caps="$(vault token capabilities "$path" 2>/dev/null || echo unknown)"
    printf '  %-58s -> %s\n' "$path" "$caps"
  done
  echo "== Path filter read hint (restricted: needs root or sudo on the exact cluster ID path) =="
  echo "  vault read sys/replication/performance/primary/paths-filter/<SECONDARY_CLUSTER_ID>"
fi

echo "All vault-enterprise performance-replication checks completed."
