#!/usr/bin/env bash
# kmip/verify.sh — read-only checks for the kmip example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

# Checks Vault Enterprise KMIP engine state only: edition/license hints, mount
# type and TTLs, non-secret kmip/config fields, scopes, role operation flags,
# and the count of issued client certificates (serial numbers are not printed).
# Strictly read-only: never calls credential/generate (which would mint a new
# private key), credential/sign, credential/lookup, or credential/revoke, and
# never prints private keys, certificates, or CA material.

PASS=0
FAIL=0
SKIP=0
ok()   { echo "[OK]   $1"; PASS=$((PASS + 1)); }
fail() { echo "[FAIL] $1"; FAIL=$((FAIL + 1)); }
skip() { echo "[SKIP] $1"; SKIP=$((SKIP + 1)); }
warn() { echo "[WARN] $1"; }
# Collapse JSON whitespace so field checks work for pretty-printed output.
flatten() { tr -d '[:space:]'; }

echo "== Context =="
vault status -format=json 2>/dev/null | grep -E '"(initialized|sealed|version)"' || warn "could not read vault status"

VERSION_STR="$(vault version 2>/dev/null || true)"
echo "vault version: ${VERSION_STR}"
if printf '%s' "$VERSION_STR" | grep -q '+ent'; then
  ok "Vault Enterprise binary (+ent)"
else
  fail "binary is not Vault Enterprise (+ent missing); KMIP needs Enterprise + ADP/KMIP"
fi

LICENSE_JSON="$(vault read -format=json sys/license/status 2>/dev/null || true)"
if printf '%s' "$LICENSE_JSON" | grep -qiE 'KMIP|ADP|Advanced Data Protection'; then
  ok "license output mentions KMIP/ADP"
elif [ -n "$LICENSE_JSON" ]; then
  warn "license feature list does not name KMIP/ADP literally (feature names vary by tier/version; the mount check below is authoritative)"
else
  skip "could not read sys/license/status (token may lack permission)"
fi

# 1. Mount type and tune.
echo "== Mount =="
MOUNT_META="$(vault secrets list -format=json 2>/dev/null | flatten | grep -o '"kmip/":{[^}]*}' || true)"
if printf '%s' "$MOUNT_META" | grep -q '"type":"kmip"'; then
  ok "kmip/ mount exists and is type kmip"
elif [ -n "$MOUNT_META" ]; then
  fail "kmip/ mount exists but is not type kmip"
else
  fail "kmip/ mount not found (enable it with vault secrets enable -path=kmip ... kmip)"
fi

TUNE_JSON="$(vault read -format=json sys/mounts/kmip/tune 2>/dev/null | flatten || true)"
if printf '%s' "$TUNE_JSON" | grep -q '"default_lease_ttl":3600'; then
  ok "kmip/ default_lease_ttl is 1h"
else
  warn "kmip/ default_lease_ttl is not 1h"
fi
if printf '%s' "$TUNE_JSON" | grep -q '"max_lease_ttl":86400'; then
  ok "kmip/ max_lease_ttl is 24h"
else
  warn "kmip/ max_lease_ttl is not 24h"
fi

# 2. Listener configuration, non-secret fields only.
echo "== Listener config =="
CFG_JSON="$(vault read -format=json kmip/config 2>/dev/null | flatten || true)"
if [ -z "$CFG_JSON" ]; then
  fail "kmip/config not readable (write kmip/config first; the first write generates the legacy KMIP CA)"
else
  ok "kmip/config is present"
  if printf '%s' "$CFG_JSON" | grep -q '"listen_addrs"'; then
    ok "kmip/config reports listen_addrs"
  else
    warn "kmip/config does not report listen_addrs on this version"
  fi
  if printf '%s' "$CFG_JSON" | grep -q '"tls_min_version":"tls12"'; then
    ok "kmip/config tls_min_version is tls12"
  else
    warn "kmip/config tls_min_version is not tls12"
  fi
  if printf '%s' "$CFG_JSON" | grep -q '"default_tls_client_ttl"'; then
    ok "kmip/config reports default_tls_client_ttl"
  else
    warn "kmip/config does not report default_tls_client_ttl on this version"
  fi
fi

# 3. Scope and roles.
echo "== Scope and roles =="
SCOPE_LIST="$(vault list -format=json kmip/scope 2>/dev/null | flatten || true)"
if printf '%s' "$SCOPE_LIST" | grep -q '"payments"'; then
  ok "scope payments exists"
else
  fail "scope payments not found (vault write -f kmip/scope/payments)"
fi

ROLE_LIST="$(vault list -format=json kmip/scope/payments/role 2>/dev/null | flatten || true)"
for role in app admin; do
  if printf '%s' "$ROLE_LIST" | grep -q "\"$role\""; then
    ok "role payments/$role exists"
  else
    fail "role payments/$role not found (vault list kmip/scope/payments/role)"
  fi
done

APP_JSON="$(vault read -format=json kmip/scope/payments/role/app 2>/dev/null | flatten || true)"
if [ -n "$APP_JSON" ]; then
  ok "role payments/app is readable"
  if printf '%s' "$APP_JSON" | grep -q '"operation_all":true'; then
    fail "role payments/app has operation_all=true; it should be limited to explicit operations"
  else
    ok "role payments/app does not have operation_all=true"
  fi
  for op in operation_create operation_get operation_encrypt operation_decrypt; do
    if printf '%s' "$APP_JSON" | grep -q "\"${op}\":true"; then
      ok "role payments/app allows ${op}"
    else
      warn "role payments/app does not report ${op}=true"
    fi
  done
  if printf '%s' "$APP_JSON" | grep -q '"tls_client_ttl"'; then
    ok "role payments/app reports tls_client_ttl"
  else
    warn "role payments/app does not report tls_client_ttl"
  fi
else
  fail "role payments/app is not readable"
fi

ADMIN_JSON="$(vault read -format=json kmip/scope/payments/role/admin 2>/dev/null | flatten || true)"
if [ -n "$ADMIN_JSON" ]; then
  ok "role payments/admin is readable"
  if printf '%s' "$ADMIN_JSON" | grep -q '"operation_all":true'; then
    ok "role payments/admin has operation_all=true (break-glass role)"
  else
    warn "role payments/admin does not report operation_all=true"
  fi
else
  fail "role payments/admin is not readable"
fi

# 4. Issued client certificates: count serial numbers only, never print them,
#    and never call credential/generate or credential/lookup here.
echo "== Client credentials =="
CRED_LIST="$(vault list -format=json kmip/scope/payments/role/app/credential 2>/dev/null | flatten || true)"
if [ -n "$CRED_LIST" ]; then
  CRED_COUNT="$(printf '%s' "$CRED_LIST" | grep -o '"[^"]*"' | wc -l | tr -d ' ')"
  ok "credential list readable; ${CRED_COUNT} serial number(s) present (not printed)"
else
  warn "no client credentials issued yet for payments/app (run Step 6 of examples/basic/README.md)"
fi

# 5. Capabilities of the current token (pure capability probes).
echo "== Caller capabilities =="
CAP_GEN="$(vault token capabilities kmip/scope/payments/role/app/credential/generate 2>/dev/null || true)"
if printf '%s' "$CAP_GEN" | grep -q 'update'; then
  ok "current token can generate credentials for payments/app"
else
  skip "current token cannot generate credentials for payments/app (expected for a bare operator policy without scope wildcard)"
fi
CAP_CFG="$(vault token capabilities kmip/config 2>/dev/null || true)"
if printf '%s' "$CAP_CFG" | grep -qE 'update|sudo'; then
  ok "current token can update kmip/config (operator)"
else
  skip "current token cannot update kmip/config (expected for the credential-broker token)"
fi

echo "== Summary: ${PASS} ok, ${FAIL} fail, ${SKIP} skip =="
echo "All vault-enterprise kmip checks completed."
if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
