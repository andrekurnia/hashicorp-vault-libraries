#!/usr/bin/env bash
# azure/verify.sh — read-only checks for the azure example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version)"' || true

echo "== Policies =="
if vault policy read azure-creds-app >/dev/null 2>&1; then
  echo "[OK] policy azure-creds-app exists"
  vault policy read azure-creds-app | grep -E '^path |capabilities' || true
else
  echo "[FAIL] policy azure-creds-app missing (run examples/basic/README.md Steps 3-4)"
fi

echo "== Azure secrets engine mount =="
if vault secrets list -format=json | grep -q '"azure/"'; then
  echo "[OK] azure/ mount present"
else
  echo "[FAIL] azure/ mount missing"
  exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^azure\//'

echo "== Root config metadata (client_secret is never returned) =="
if vault read -format=json azure/config >/dev/null 2>&1; then
  echo "[OK] azure/config configured"
  vault read -format=json azure/config \
    | grep -E '"(subscription_id|tenant_id|client_id|environment|root_password_ttl)"' || true

  echo "== Role configuration (no credentials) =="
  if vault read -format=json azure/roles/app-reader >/dev/null 2>&1; then
    echo "[OK] azure/roles/app-reader exists"
    vault read -format=json azure/roles/app-reader \
      | grep -E '"(ttl|max_ttl|explicit_max_ttl|azure_roles)"' || true
  else
    echo "[INFO] azure/roles/app-reader not created yet (see examples/basic/README.md reference section)"
  fi
  echo "-- roles in mount --"
  vault list azure/roles 2>/dev/null || true
else
  echo "[INFO] azure/config not configured (expected on the local walkthrough; needs a non-production Azure subscription)"
fi

echo "== Capability probes for current token =="
for path in azure/creds/app-reader azure/roles/app-reader azure/config; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Current token metadata =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All azure checks completed."
