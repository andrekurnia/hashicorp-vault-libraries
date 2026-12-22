#!/usr/bin/env bash
# totp/verify.sh — read-only checks for the totp example.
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
for policy in totp-enrollment-admin totp-code-reader; do
  if vault policy read "$policy" >/dev/null 2>&1; then
    echo "[OK] policy $policy exists"
    vault policy read "$policy" | grep -E '^path |capabilities' || true
  else
    echo "[FAIL] policy $policy missing (run examples/basic/README.md Step 3)"
  fi
done

echo "== TOTP secrets engine mount =="
if vault secrets list -format=json | grep -q '"totp/"'; then
  echo "[OK] totp/ mount present"
else
  echo "[FAIL] totp/ mount missing"
  exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^totp\//'

echo "== Enrolled keys (names and metadata only; never totp/code/*) =="
if vault list -format=json totp/keys >/dev/null 2>&1; then
  echo "-- keys in mount --"
  vault list totp/keys 2>/dev/null || true
else
  echo "[INFO] no keys enrolled yet (see examples/basic/README.md Step 5)"
fi
if vault read -format=json totp/keys/alice-totp >/dev/null 2>&1; then
  echo "[OK] totp/keys/alice-totp exists"
  # Reads return metadata only: issuer, account_name, period, algorithm, digits.
  vault read -format=json totp/keys/alice-totp \
    | grep -E '"(issuer|account_name|period|algorithm|digits)"' || true
else
  echo "[INFO] totp/keys/alice-totp not enrolled yet (see examples/basic/README.md Step 5)"
fi

echo "== Capability probes for current token =="
for path in totp/code/alice-totp totp/keys/alice-totp totp/keys; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Current token metadata =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All totp checks completed."
