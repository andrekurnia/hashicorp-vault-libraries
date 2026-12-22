#!/usr/bin/env bash
# jwt/verify.sh — read-only checks for the jwt example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== JWT auth mount =="
if vault auth list -format=json | grep -q '"jwt/"'; then
  echo "[OK] jwt/ auth mount present"
  vault auth list -format=json | grep -A 12 '"jwt/"' | grep -E '"(type|default_lease_ttl|max_lease_ttl|accessor)"' || true
else
  echo "[FAIL] jwt/ auth mount missing"; exit 1
fi

echo "== Policies present =="
for p in ci-config-reader jwt-login; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== JWT auth config (non-sensitive fields only; key material is counted, never printed) =="
if vault read -format=json auth/jwt/config >/dev/null 2>&1; then
  echo "[OK] auth/jwt/config is set"
  vault read -format=json auth/jwt/config \
    | grep -E '"(bound_issuer|default_role|jwt_supported_algs|oidc_discovery_url|jwks_url|jwt_issuer)"' || true
  # Count PEM public keys (local validation mode) without printing any key bytes.
  keycount="$(vault read -format=json auth/jwt/config | grep -c 'PUBLIC KEY' || true)"
  echo "[OK] PEM public key entries visible in config: $keycount"
else
  echo "[FAIL] auth/jwt/config missing"; exit 1
fi

echo "== JWT role ci-deploy (configuration only) =="
if vault read -format=json auth/jwt/role/ci-deploy >/dev/null 2>&1; then
  echo "[OK] role ci-deploy exists"
  vault read -format=json auth/jwt/role/ci-deploy \
    | grep -E '"(role_type|user_claim|bound_audiences|bound_claims|claim_mappings|token_policies|token_ttl|token_max_ttl|token_type|token_no_default_policy)"' || true
else
  echo "[FAIL] role ci-deploy missing"; exit 1
fi

echo "== KV v2 mount and metadata only (no values) =="
vault secrets list -format=json | grep -q '"secret/"' && echo "[OK] secret/ mount present" || { echo "[FAIL] secret/ mount missing"; exit 1; }
vault kv metadata get -format=json secret/ci/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Current token metadata (lookup-self: never prints the token ID or accessor) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|orphan|path)"' || true

echo "== Capability probes for the current token =="
for path in secret/data/ci/config auth/jwt/login auth/jwt/role/ci-deploy auth/jwt/config; do
  printf '  %-30s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All jwt checks completed."
