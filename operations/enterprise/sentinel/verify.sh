#!/usr/bin/env bash
# sentinel/verify.sh — read-only checks for the sentinel example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

# Checks Vault Enterprise Sentinel state only: license feature, EGP/RGP policy
# presence and settings, ACL policy presence, KV v2 mount TTLs, and the
# current token's capabilities. Read-only: no policy, secret, or mount is
# created, changed, or deleted. Set VAULT_TOKEN to an operator token first;
# root works too.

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

# 1. Enterprise binary and licensed Sentinel feature.
VERSION_STR="$(vault version 2>/dev/null || true)"
echo "vault version: ${VERSION_STR}"
if printf '%s' "$VERSION_STR" | grep -q '+ent'; then
  ok "Vault Enterprise binary (+ent)"
else
  fail "binary is not Vault Enterprise (+ent missing); Sentinel needs Vault Enterprise"
fi

LICENSE_JSON="$(vault read -format=json sys/license/status 2>/dev/null || true)"
if printf '%s' "$LICENSE_JSON" | grep -q '"Sentinel"'; then
  ok "license reports the Sentinel feature"
elif [ -n "$LICENSE_JSON" ]; then
  fail "license feature list does not mention Sentinel"
else
  skip "could not read sys/license/status (token may lack permission)"
fi

# 2. EGP policies installed by the walkthrough.
echo "== EGP =="
EGP_LIST="$(vault list -format=json sys/policies/egp 2>/dev/null || true)"
if printf '%s' "$EGP_LIST" | grep -q '"deny-prod-delete"'; then
  ok "EGP deny-prod-delete is present"
else
  fail "EGP deny-prod-delete is missing (run Step 6 of examples/basic/README.md)"
fi

EGP_JSON="$(vault read -format=json sys/policies/egp/deny-prod-delete 2>/dev/null | flatten || true)"
if [ -n "$EGP_JSON" ]; then
  EGP_LEVEL="$(printf '%s' "$EGP_JSON" | grep -o '"enforcement_level":"[^"]*"' | head -n 1 | cut -d'"' -f4 || true)"
  if [ "$EGP_LEVEL" = "hard-mandatory" ]; then
    ok "EGP deny-prod-delete enforcement_level is hard-mandatory"
  else
    fail "EGP deny-prod-delete enforcement_level is '${EGP_LEVEL:-unknown}', expected hard-mandatory"
  fi
  if printf '%s' "$EGP_JSON" | grep -q 'secret/data/prod'; then
    ok "EGP deny-prod-delete is attached to secret/data/prod paths"
  else
    fail "EGP deny-prod-delete does not list secret/data/prod paths"
  fi
else
  fail "could not read sys/policies/egp/deny-prod-delete"
fi

# 3. RGP policies installed by the walkthrough.
echo "== RGP =="
RGP_LIST="$(vault list -format=json sys/policies/rgp 2>/dev/null | flatten || true)"
for rgp in restrict-token-ttl restrict-token-policies; do
  if printf '%s' "$RGP_LIST" | grep -q "\"$rgp\""; then
    ok "RGP $rgp is present"
  else
    fail "RGP $rgp is missing (run Step 6 of examples/basic/README.md)"
  fi
done

TTL_LEVEL="$(vault read -format=json sys/policies/rgp/restrict-token-ttl 2>/dev/null | flatten \
  | grep -o '"enforcement_level":"[^"]*"' | head -n 1 | cut -d'"' -f4 || true)"
if [ "$TTL_LEVEL" = "hard-mandatory" ]; then
  ok "RGP restrict-token-ttl enforcement_level is hard-mandatory"
else
  fail "RGP restrict-token-ttl enforcement_level is '${TTL_LEVEL:-unknown}', expected hard-mandatory"
fi

POL_LEVEL="$(vault read -format=json sys/policies/rgp/restrict-token-policies 2>/dev/null | flatten \
  | grep -o '"enforcement_level":"[^"]*"' | head -n 1 | cut -d'"' -f4 || true)"
if [ "$POL_LEVEL" = "soft-mandatory" ]; then
  ok "RGP restrict-token-policies enforcement_level is soft-mandatory"
else
  fail "RGP restrict-token-policies enforcement_level is '${POL_LEVEL:-unknown}', expected soft-mandatory"
fi

# 4. ACL policies used by the walkthrough.
echo "== ACL policies =="
ACL_LIST="$(vault list -format=json sys/policies/acl 2>/dev/null | flatten || true)"
for pol in sentinel-admin prod-data-admin app-readonly token-minter; do
  if printf '%s' "$ACL_LIST" | grep -q "\"$pol\""; then
    ok "ACL policy $pol is present"
  else
    warn "ACL policy $pol is not present (expected after Step 4; fine after teardown)"
  fi
done

# 5. KV v2 mount and its lease TTLs (metadata only, no secret data).
echo "== KV v2 mount =="
MOUNT_META="$(vault secrets list -format=json 2>/dev/null | flatten | grep -o '"secret/":{[^}]*}' || true)"
if printf '%s' "$MOUNT_META" | grep -q '"type":"kv"'; then
  ok "secret/ mount is type kv"
else
  warn "secret/ mount not found or not type kv"
fi
TUNE_JSON="$(vault read -format=json sys/mounts/secret/tune 2>/dev/null | flatten || true)"
if printf '%s' "$TUNE_JSON" | grep -q '"default_lease_ttl":3600'; then
  ok "secret/ default_lease_ttl is 1h"
else
  warn "secret/ default_lease_ttl is not 1h (expected after Step 3)"
fi
if printf '%s' "$TUNE_JSON" | grep -q '"max_lease_ttl":86400'; then
  ok "secret/ max_lease_ttl is 24h"
else
  warn "secret/ max_lease_ttl is not 24h (expected after Step 3)"
fi

# 6. Capabilities of the current token (no secret reads, pure capability
#    probes). These pass for an operator/root token and are informational.
echo "== Caller capabilities =="
if vault token capabilities sys/policies/egp/deny-prod-delete 2>/dev/null | grep -qE 'create|update|sudo'; then
  ok "current token can manage EGP policies"
else
  skip "current token cannot manage EGP policies (expected for app/minter demo tokens)"
fi
if vault token capabilities secret/data/prod/payments/config 2>/dev/null | grep -qE 'delete|update|sudo'; then
  warn "current token can delete secret/data/prod/payments/config per ACL (EGP deny-prod-delete still applies at request time)"
else
  ok "current token has no ACL delete on secret/data/prod/payments/config"
fi

echo "== Summary: ${PASS} ok, ${FAIL} fail, ${SKIP} skip =="
echo "All vault-enterprise sentinel checks completed."
if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
