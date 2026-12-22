#!/usr/bin/env bash
# dr-replication/verify.sh — read-only checks for the dr-replication example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi
# Vault Enterprise DR replication: every check below is a GET/read or a
# capability probe. No write, promote, demote, token, or key command is run.
# Run once with VAULT_ADDR pointing at each cluster (primary and secondary).

echo "== Health and version =="
vault status -format=json | grep -E '"(initialized|sealed|version|cluster_name)"' || true

echo "== License feature check (needs VAULT_TOKEN) =="
if [ -n "${VAULT_TOKEN:-}" ]; then
  if vault read -format=json sys/license/status 2>/dev/null | grep -q '"DR Replication"'; then
    echo "[OK] license lists DR Replication"
  else
    echo "[WARN] could not confirm DR Replication in license features (token may lack access)"
  fi
else
  echo "[SKIP] VAULT_TOKEN not set; skipping authenticated license check"
fi

echo "== DR replication status (unauthenticated read) =="
STATUS_JSON="$(vault read -format=json sys/replication/dr/status 2>/dev/null || true)"
if [ -z "$STATUS_JSON" ] || ! printf '%s\n' "$STATUS_JSON" | grep -q '"mode"'; then
  echo "[FAIL] DR replication is not enabled on this cluster (no mode field)"
  exit 1
fi

# Print only status fields; never tokens, wrapping tokens, or keys.
printf '%s\n' "$STATUS_JSON" \
  | grep -E '"(mode|state|connection_state|connection_status|last_dr_wal|last_remote_wal|known_secondaries|secondary_id|primary_cluster_addr|corrupted_merkle_tree)"' \
  || true

MODE="$(printf '%s\n' "$STATUS_JSON" | sed -n 's/.*"mode"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
STATE="$(printf '%s\n' "$STATUS_JSON" | sed -n 's/.*"state"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
CONN_STATE="$(printf '%s\n' "$STATUS_JSON" | sed -n 's/.*"connection_state"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"

case "$MODE" in
  primary)
    echo "[OK] cluster is a DR primary (state: ${STATE:-unknown})"
    if printf '%s\n' "$STATUS_JSON" | grep -q '"known_secondaries"'; then
      echo "[OK] known_secondaries field present"
    else
      echo "[WARN] no known_secondaries yet; no secondary has registered"
    fi
    ;;
  secondary)
    echo "[OK] cluster is a DR secondary (state: ${STATE:-unknown})"
    if [ "${STATE:-}" = "stream-wals" ] && [ "${CONN_STATE:-}" = "ready" ]; then
      echo "[OK] secondary is streaming WALs and connection_state is ready"
    else
      echo "[WARN] secondary is not fully caught up yet (state=${STATE:-unknown}, connection_state=${CONN_STATE:-unknown})"
    fi
    ;;
  *)
    echo "[WARN] unexpected DR mode: ${MODE:-empty}"
    ;;
esac

echo "== Combined replication status (DR + performance) =="
vault read -format=json sys/replication/status 2>/dev/null \
  | grep -E '"(mode|state|connection_state)"' || true

if [ -n "${VAULT_TOKEN:-}" ]; then
  echo "== Capability probe for current token (informational) =="
  for path in \
    sys/replication/dr/status \
    sys/replication/dr/primary/secondary-token \
    sys/replication/dr/secondary/promote
  do
    caps="$(vault token capabilities "$path" 2>/dev/null || echo unknown)"
    printf '  %-52s -> %s\n' "$path" "$caps"
  done
fi

echo "All vault-enterprise dr-replication checks completed."
