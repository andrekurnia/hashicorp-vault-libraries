#!/usr/bin/env bash
# secrets/kv/verify.sh — read-only checks for the KV v2 folder.
# Never prints secret values: only mount config, metadata, key names, policies and capabilities.
# It performs no writes, creates nothing, revokes nothing and never calls `vault kv get`.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in app-read-config app-writer kv-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== KV v2 mount (secret/) =="
if vault secrets list -format=json | grep -q '"secret/"'; then
  echo "[OK] secret/ mount present"
else
  echo "[FAIL] secret/ mount missing"; exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^secret\//'

echo "== KV metadata only (no values) =="
if vault kv metadata get -format=json secret/app/config >/dev/null 2>&1; then
  echo "[OK] secret/app/config exists (KV v2 metadata readable)"
  vault kv metadata get -format=json secret/app/config \
    | grep -E '"(current_version|max_versions|cas_required|delete_version_after|created_time|deletion_time|destroyed)"' || true
else
  echo "[FAIL] secret/app/config metadata not readable"; exit 1
fi

echo "== Key names only (no values) =="
vault kv list -format=json secret/app | grep -E '^\[|^[[:space:]]*"' || true

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for current token =="
for path in secret/data/app/config secret/metadata/app secret/data/app/other secret/destroy/app/config; do
  printf '  %-32s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All secrets/kv checks completed."
