#!/usr/bin/env bash
# auth/gcp/verify.sh — read-only checks for the GCP auth example.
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
for p in gcp-login gcp-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== gcp auth mount =="
if vault auth list -format=json | grep -q '"gcp/"'; then
  echo "[OK] auth/gcp/ mount present"
else
  echo "[FAIL] auth/gcp/ mount missing"; exit 1
fi
vault auth list -detailed | awk 'NR==1 || /^gcp\//'

echo "== Mount tune (TTLs) =="
vault read -format=json sys/auth/gcp/tune \
  | grep -E '"(default_lease_ttl|max_lease_ttl|token_type)"' || true

echo "== Mount config (selected fields; credentials are never printed) =="
if vault read -format=json auth/gcp/config 2>/dev/null | grep -q '"iam_alias"'; then
  vault read -format=json auth/gcp/config | grep -E '"(iam_alias|gce_alias|custom_endpoint)"' || true
  echo "[OK] auth/gcp/config readable"
else
  echo "[SKIP] auth/gcp/config not written (optional when Vault runs with ADC on GCE/GKE)"
fi

echo "== Roles (names only) =="
if vault list -format=json auth/gcp/roles | grep -q '"dev-role"'; then
  echo "[OK] gcp role dev-role exists"
else
  echo "[FAIL] gcp role dev-role missing"; exit 1
fi

echo "== Role dev-role metadata (constraints and TTLs) =="
vault read -format=json auth/gcp/role/dev-role \
  | grep -E '"(type|bound_service_accounts|bound_projects|bound_zones|bound_labels|token_policies|token_ttl|token_max_ttl|max_jwt_exp)"' || true

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in auth/gcp/login auth/gcp/role/dev-role; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All auth/gcp checks completed."
