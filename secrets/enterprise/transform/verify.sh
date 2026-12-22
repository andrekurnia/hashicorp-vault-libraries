#!/usr/bin/env bash
# transform/verify.sh — read-only checks for the transform example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

# Checks Vault Enterprise Transform engine state only: license/edition hints,
# mount type and TTLs, role, template, transformation configuration, and
# tokenization key ring metadata. Strictly read-only: never calls
# transform/encode or transform/decode, never prints encoded or decoded data.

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
  fail "binary is not Vault Enterprise (+ent missing); Transform needs Enterprise + ADP Transform"
fi

LICENSE_JSON="$(vault read -format=json sys/license/status 2>/dev/null || true)"
if printf '%s' "$LICENSE_JSON" | grep -qi 'Transform'; then
  ok "license output mentions Transform"
elif [ -n "$LICENSE_JSON" ]; then
  warn "license feature list does not name Transform literally (feature names vary by tier/version; the mount check below is authoritative)"
else
  skip "could not read sys/license/status (token may lack permission)"
fi

# 1. Mount type and tune.
echo "== Mount =="
MOUNT_META="$(vault secrets list -format=json 2>/dev/null | flatten | grep -o '"transform/":{[^}]*}' || true)"
if printf '%s' "$MOUNT_META" | grep -q '"type":"transform"'; then
  ok "transform/ mount exists and is type transform"
elif [ -n "$MOUNT_META" ]; then
  fail "transform/ mount exists but is not type transform"
else
  fail "transform/ mount not found (enable it with vault secrets enable -path=transform ... transform)"
fi

TUNE_JSON="$(vault read -format=json sys/mounts/transform/tune 2>/dev/null | flatten || true)"
if printf '%s' "$TUNE_JSON" | grep -q '"default_lease_ttl":3600'; then
  ok "transform/ default_lease_ttl is 1h"
else
  warn "transform/ default_lease_ttl is not 1h"
fi
if printf '%s' "$TUNE_JSON" | grep -q '"max_lease_ttl":86400'; then
  ok "transform/ max_lease_ttl is 24h"
else
  warn "transform/ max_lease_ttl is not 24h"
fi

# 2. Role.
echo "== Role =="
ROLE_JSON="$(vault read -format=json transform/role/payments 2>/dev/null | flatten || true)"
if [ -n "$ROLE_JSON" ]; then
  ok "role payments exists"
  for t in ccn-fpe ccn-masking ccn-tokenization acct-fpe; do
    if printf '%s' "$ROLE_JSON" | grep -q "\"$t\""; then
      ok "role payments lists transformation $t"
    else
      fail "role payments does not list transformation $t"
    fi
  done
else
  fail "role payments not found (vault read transform/role/payments)"
fi

# 3. Transformations (metadata only).
echo "== Transformations =="
for pair in "ccn-fpe:fpe" "acct-fpe:fpe" "ccn-masking:masking" "ccn-tokenization:tokenization"; do
  tname="${pair%%:*}"
  ttype="${pair##*:}"
  TJSON="$(vault read -format=json "transform/transformation/${tname}" 2>/dev/null | flatten || true)"
  if [ -z "$TJSON" ]; then
    fail "transformation $tname not found"
    continue
  fi
  if printf '%s' "$TJSON" | grep -q "\"type\":\"${ttype}\""; then
    ok "transformation $tname has type $ttype"
  else
    fail "transformation $tname is not type $ttype"
  fi
  if printf '%s' "$TJSON" | grep -q '"payments"'; then
    ok "transformation $tname allowed_roles includes payments"
  else
    fail "transformation $tname allowed_roles does not include payments"
  fi
  if [ "$ttype" = "fpe" ]; then
    if printf '%s' "$TJSON" | grep -q '"fpe_algorithm"'; then
      if printf '%s' "$TJSON" | grep -q '"fpe_algorithm":"ff1"'; then
        ok "transformation $tname uses FF1"
      else
        fail "transformation $tname does not report fpe_algorithm ff1"
      fi
    else
      skip "transformation $tname does not expose fpe_algorithm on this Vault version"
    fi
  fi
  if [ "$ttype" = "masking" ]; then
    if printf '%s' "$TJSON" | grep -q '"masking_character":"X"'; then
      ok "transformation $tname masking_character is X"
    else
      warn "transformation $tname masking_character is not X"
    fi
  fi
  if [ "$ttype" = "tokenization" ]; then
    if printf '%s' "$TJSON" | grep -q '"720h"'; then
      ok "transformation $tname max_ttl is 720h"
    else
      warn "transformation $tname max_ttl is not 720h"
    fi
  fi
done

echo "== Lists =="
T_LIST="$(vault list -format=json transform/transformation 2>/dev/null | flatten || true)"
for t in ccn-fpe ccn-masking ccn-tokenization acct-fpe; do
  if printf '%s' "$T_LIST" | grep -q "\"$t\""; then
    ok "list transform/transformation includes $t"
  else
    fail "list transform/transformation is missing $t"
  fi
done

# 4. Custom template (built-in templates cannot be read back as user resources).
echo "== Template =="
TPL_JSON="$(vault read -format=json transform/template/acct-number 2>/dev/null | flatten || true)"
if [ -n "$TPL_JSON" ]; then
  ok "template acct-number exists"
  if printf '%s' "$TPL_JSON" | grep -q '"encode_format"'; then
    ok "template acct-number has encode_format"
  else
    warn "template acct-number does not report encode_format"
  fi
  if printf '%s' "$TPL_JSON" | grep -q 'last-three'; then
    ok "template acct-number defines decode format last-three"
  else
    warn "template acct-number does not define decode format last-three"
  fi
else
  fail "template acct-number not found"
fi

# 5. Tokenization key ring metadata (versions and rotation settings only).
echo "== Tokenization key ring =="
KEY_JSON="$(vault read -format=json transform/tokenization/keys/ccn-tokenization 2>/dev/null | flatten || true)"
if [ -n "$KEY_JSON" ]; then
  ok "tokenization key ring for ccn-tokenization exists"
  for field in latest_version min_available_version min_decryption_version auto_rotate_period; do
    if printf '%s' "$KEY_JSON" | grep -q "\"${field}\""; then
      ok "key ring metadata reports ${field}"
    else
      warn "key ring metadata does not report ${field} on this version"
    fi
  done
else
  fail "tokenization key ring for ccn-tokenization not found"
fi

# 6. Capabilities of the current token (pure capability probes; no data calls).
echo "== Caller capabilities =="
CAP_ENC="$(vault token capabilities transform/encode/payments 2>/dev/null || true)"
if printf '%s' "$CAP_ENC" | grep -q 'update'; then
  ok "current token can call transform/encode/payments"
else
  skip "current token cannot call transform/encode/payments (expected for the operator token)"
fi
CAP_ROLE="$(vault token capabilities transform/role/payments 2>/dev/null || true)"
if printf '%s' "$CAP_ROLE" | grep -q 'deny'; then
  ok "current token is denied transform/role/payments (least-privilege app token)"
else
  skip "current token can read transform/role/payments (expected for the operator token)"
fi

echo "== Summary: ${PASS} ok, ${FAIL} fail, ${SKIP} skip =="
echo "All vault-enterprise transform checks completed."
if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
