#!/usr/bin/env bash
# auth/github/verify.sh — read-only checks for the GitHub auth example.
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
for p in github-login github-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== github auth mount =="
if vault auth list -format=json | grep -q '"github/"'; then
  echo "[OK] auth/github/ mount present"
else
  echo "[FAIL] auth/github/ mount missing"; exit 1
fi
vault auth list -detailed | awk 'NR==1 || /^github\//'

echo "== Mount tune (TTLs) =="
vault read -format=json sys/auth/github/tune \
  | grep -E '"(default_lease_ttl|max_lease_ttl|token_type)"' || true

echo "== Mount config (selected non-secret fields) =="
if vault read -format=json auth/github/config 2>/dev/null | grep -q '"organization"'; then
  vault read -format=json auth/github/config \
    | grep -E '"(organization|organization_id|base_url|token_policies|token_ttl|token_max_ttl|ttl|max_ttl)"' || true
  echo "[OK] auth/github/config readable"
else
  echo "[SKIP] auth/github/config not written yet"
fi

echo "== Team mapping for team 'dev' =="
if vault read -format=json auth/github/map/teams/dev 2>/dev/null | grep -q '"value"'; then
  vault read -format=json auth/github/map/teams/dev | grep -E '"value"' || true
  echo "[OK] team map dev exists"
else
  echo "[SKIP] team map dev not written yet"
fi

echo "== User mappings (names only) =="
vault list -format=json auth/github/map/users 2>/dev/null || echo "[SKIP] no user mappings readable"

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in auth/github/login auth/github/config; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All auth/github checks completed."
