#!/usr/bin/env bash
# secrets/pki/verify.sh — read-only checks for the PKI folder.
# Never prints private keys and never dumps certificates: only mount config, role fields,
# issuer/CRL metadata, policy names and token capabilities.
# Performs no writes, generates nothing, revokes nothing.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in pki-app-issue pki-operator pki-root-signer; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== PKI mounts (pki/ root, pki_int/ intermediate) =="
for m in pki/ pki_int/; do
  if vault secrets list -format=json | grep -q "\"$m\""; then
    echo "[OK] $m mount present"
  else
    echo "[FAIL] $m mount missing"; exit 1
  fi
done
vault secrets list -detailed | awk 'NR==1 || /^pki/'

echo "== Issuing role (pki_int/roles/web) =="
if vault read pki_int/roles/web >/dev/null 2>&1; then
  echo "[OK] role web exists"
  vault read pki_int/roles/web \
    | grep -E '^(allowed_domains|allow_subdomains|allow_bare_domains|allow_any_name|allow_wildcard_certificates|enforce_hostnames|key_type|ttl|max_ttl|no_store|require_cn)\b' || true
else
  echo "[FAIL] role web missing"; exit 1
fi

echo "== Issuers =="
if vault list -format=json pki_int/issuers >/dev/null 2>&1; then
  echo "[OK] pki_int/issuers listable"
  vault list -format=json pki_int/issuers
else
  echo "[FAIL] pki_int/issuers not listable"; exit 1
fi
vault read pki_int/issuer/default \
  | grep -E '"(issuer_name|serial_number|not_after|usage)"' || true
vault read pki_int/config/issuers | grep -E '"default"' || true

echo "== Stored certificate serials (count only) =="
if vault list -format=json pki_int/certs >/dev/null 2>&1; then
  COUNT="$(vault list -format=json pki_int/certs | grep -o '"[0-9a-fA-F:-]\{2,\}"' | wc -l | tr -d ' ')"
  echo "[OK] pki_int/certs listable (${COUNT} serial(s) stored)"
else
  echo "[FAIL] pki_int/certs not listable"; exit 1
fi

echo "== CRL summary (no certificates printed) =="
vault read -format=json pki_int/cert/crl \
  | grep -o '"issuer":"[^"]*"\|"revoked_certificates"' | head -n 5 || true
echo "  revoked entries: $(vault read -format=json pki_int/cert/crl | grep -o '"serial_number"' | wc -l | tr -d ' ')"

echo "== Root mount (break-glass surface) =="
vault read pki/issuer/default \
  | grep -E '"(issuer_name|serial_number|not_after|usage)"' || true

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for current token =="
for path in pki_int/issue/web pki_int/sign/web pki_int/revoke pki_int/tidy pki/root/sign-intermediate; do
  printf '  %-32s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All secrets/pki checks completed."
