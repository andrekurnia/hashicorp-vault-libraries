#!/usr/bin/env bash
# secrets/database/verify.sh — read-only checks for the database secrets engine example.
# Never prints secret values and never reads credential endpoints
# (no `vault read database/creds/...`, no `vault read database/static-creds/...`).
# Only status, policies, mount config, role metadata, connection metadata and capabilities.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in db-app-readonly db-app-static db-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== Database mount =="
if vault secrets list -format=json | grep -q '"database/"'; then
  echo "[OK] database/ mount present"
else
  echo "[FAIL] database/ mount missing"; exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^database\//'

echo "== Roles listed (names only) =="
ROLES="$(vault list -format=json database/roles 2>/dev/null || echo '[]')"
if echo "$ROLES" | grep -q '"app-readonly"'; then
  echo "[OK] dynamic role app-readonly listed"
else
  echo "[FAIL] dynamic role app-readonly missing"; exit 1
fi
STATIC_ROLES="$(vault list -format=json database/static-roles 2>/dev/null || echo '[]')"
if echo "$STATIC_ROLES" | grep -q '"app-static"'; then
  echo "[OK] static role app-static listed"
else
  echo "[FAIL] static role app-static missing"; exit 1
fi

echo "== Dynamic role metadata (no credentials) =="
vault read -format=json database/roles/app-readonly \
  | grep -E '^[[:space:]]*"(db_name|default_ttl|max_ttl|credential_type|renew_statements|revocation_statements)"' || true

echo "== Static role metadata (no credentials) =="
vault read -format=json database/static-roles/app-static \
  | grep -E '^[[:space:]]*"(db_name|username|rotation_period|rotation_statements)"' || true

echo "== Connection metadata (no password, never returned by Vault on read) =="
CONFIGS="$(vault list -format=json database/config 2>/dev/null || echo '[]')"
echo "$CONFIGS" | grep -q '"postgres"' && echo "[OK] connection postgres listed" || { echo "[FAIL] connection postgres missing"; exit 1; }
vault read -format=json database/config/postgres \
  | grep -E '^[[:space:]]*"(plugin_name|allowed_roles|password_policy|verify_connection)"' || true

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for current token (no credential reads) =="
for path in database/creds/app-readonly database/creds/app-static database/static-creds/app-static database/roles/app-readonly database/rotate-root/postgres; do
  printf '  %-36s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All database checks completed."
