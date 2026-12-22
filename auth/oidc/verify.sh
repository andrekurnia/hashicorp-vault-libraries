#!/usr/bin/env bash
# oidc/verify.sh — read-only checks for the oidc example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== OIDC auth mount =="
if vault auth list -format=json | grep -q '"oidc/"'; then
  echo "[OK] oidc/ auth mount present"
  vault auth list -format=json | grep -A 12 '"oidc/"' | grep -E '"(type|default_lease_ttl|max_lease_ttl|accessor)"' || true
else
  echo "[FAIL] oidc/ auth mount missing"; exit 1
fi

echo "== Policies present =="
for p in oidc-readonly-app oidc-login-helper; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== OIDC auth config (named non-sensitive fields only; client secret is never printed) =="
if vault read -format=json auth/oidc/config >/dev/null 2>&1; then
  echo "[OK] auth/oidc/config is set"
  vault read -format=json auth/oidc/config \
    | grep -E '"(oidc_discovery_url|oidc_client_id|bound_issuer|default_role|oidc_response_mode|oidc_response_types)"' || true
else
  echo "[FAIL] auth/oidc/config missing"; exit 1
fi

echo "== OIDC role human-readonly (configuration only) =="
if vault read -format=json auth/oidc/role/human-readonly >/dev/null 2>&1; then
  echo "[OK] role human-readonly exists"
  vault read -format=json auth/oidc/role/human-readonly \
    | grep -E '"(role_type|user_claim|groups_claim|oidc_scopes|allowed_redirect_uris|bound_claims|token_policies|token_ttl|token_max_ttl|token_type|token_no_default_policy)"' || true
else
  echo "[FAIL] role human-readonly missing"; exit 1
fi

echo "== External identity group vault-readonly (IdP group -> policy mapping) =="
if vault read -format=json identity/group/name/vault-readonly >/dev/null 2>&1; then
  echo "[OK] external identity group vault-readonly exists"
  vault read -format=json identity/group/name/vault-readonly \
    | grep -E '"(name|type|policies)"' || true
else
  echo "[FAIL] external identity group vault-readonly missing"; exit 1
fi

echo "== KV v2 mount and metadata only (no values) =="
if vault secrets list -format=json | grep -q '"secret/"'; then
  echo "[OK] secret/ mount present"
else
  echo "[FAIL] secret/ mount missing"; exit 1
fi
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Current token metadata (lookup-self: never prints the token ID or accessor) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|orphan|path)"' || true

echo "== Capability probes for the current token =="
for path in secret/data/app/config auth/oidc/role/human-readonly auth/oidc/config identity/group; do
  printf '  %-36s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All oidc checks completed."
