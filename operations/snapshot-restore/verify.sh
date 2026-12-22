#!/usr/bin/env bash
# operations/snapshot-restore/verify.sh — read-only checks for the snapshot-restore example.
# Never prints secret values: only seal state, peer membership, token metadata and effective
# capabilities. Never takes, restores, writes or revokes anything.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Node status =="
status_json="$(vault status -format=json 2>/dev/null || true)"
printf '%s\n' "$status_json" | grep -E '"(initialized|sealed|ha_enabled|version)"' || true
if ! printf '%s\n' "$status_json" | grep -q '"sealed": *false'; then
  echo "[FAIL] node is sealed or unreachable; unseal it (use the ORIGINAL unseal keys after a restore)"
  exit 1
fi
echo "[OK] node is unsealed"

echo "== Raft peers (vault operator raft list-peers) =="
if peer_table="$(vault operator raft list-peers 2>/dev/null)"; then
  printf '%s\n' "$peer_table"
  if printf '%s\n' "$peer_table" | grep -q 'true'; then
    echo "[OK] at least one voting peer reported"
  else
    echo "[FAIL] no voting peer reported; the Raft cluster has no leader"
    exit 1
  fi
else
  echo "[FAIL] cannot read sys/storage/raft/configuration (token needs the snapshot-operator policy)"
  exit 1
fi

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in \
  sys/storage/raft/snapshot \
  sys/storage/raft/snapshot-force \
  sys/storage/raft/configuration \
  sys/storage/raft/remove-peer \
  sys/policy; do
  printf '  %-42s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All snapshot-restore checks completed."
