#!/usr/bin/env bash
# vault-core/verify.sh — read-only checks for the vault-core example.
# Never prints secret values: only status, metadata, policies and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in app-read-config lease-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== KV v2 mount =="
vault secrets list -format=json | grep -q '"secret/"' && echo "[OK] secret/ mount present" || { echo "[FAIL] secret/ mount missing"; exit 1; }
vault secrets list -detailed | awk 'NR==1 || /^secret\//'

echo "== KV metadata only (no values) =="
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for current token =="
for path in secret/data/app/config secret/metadata/app; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All vault-core checks completed."
