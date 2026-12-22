#!/usr/bin/env bash
# auth/azure/verify.sh — read-only checks for the Azure auth example.
# Never prints secret values: only status, metadata, TTLs, selected config fields and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in azure-login azure-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== azure auth mount =="
if vault auth list -format=json | grep -q '"azure/"'; then
  echo "[OK] auth/azure/ mount present"
else
  echo "[FAIL] auth/azure/ mount missing"; exit 1
fi
vault auth list -detailed | awk 'NR==1 || /^azure\//'

echo "== Mount tune (TTLs) =="
vault read -format=json sys/auth/azure/tune \
  | grep -E '"(default_lease_ttl|max_lease_ttl|token_type)"' || true

echo "== Mount config (selected fields; client_secret is never printed) =="
if vault read -format=json auth/azure/config 2>/dev/null | grep -q '"tenant_id"'; then
  vault read -format=json auth/azure/config | grep -E '"(tenant_id|resource|environment|client_id)"' || true
  echo "[OK] auth/azure/config readable"
else
  echo "[SKIP] auth/azure/config not written yet"
fi

echo "== Roles (names only; collection path is auth/azure/role) =="
if vault list -format=json auth/azure/role | grep -q '"dev-role"'; then
  echo "[OK] azure role dev-role exists"
else
  echo "[FAIL] azure role dev-role missing"; exit 1
fi

echo "== Role dev-role metadata (constraints and TTLs) =="
vault read -format=json auth/azure/role/dev-role \
  | grep -E '"(bound_service_principal_ids|bound_group_ids|bound_subscription_ids|bound_resource_groups|bound_locations|bound_scale_sets|token_policies|token_ttl|token_max_ttl)"' || true

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in auth/azure/login auth/azure/role/dev-role; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All auth/azure checks completed."
