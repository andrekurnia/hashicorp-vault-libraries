#!/usr/bin/env bash
# auth/cert/verify.sh — read-only checks for the cert auth example.
# Never prints secret values: only status, metadata, constraints, TTLs and token metadata.
# Run it with an operator token and VAULT_ADDR/VAULT_CACERT pointing at the TLS listener.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in cert-login cert-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== cert auth mount =="
if vault auth list -format=json | grep -q '"cert/"'; then
  echo "[OK] auth/cert/ mount present"
else
  echo "[FAIL] auth/cert/ mount missing"; exit 1
fi
vault auth list -detailed | awk 'NR==1 || /^cert\//'

echo "== Mount tune (TTLs) =="
vault read -format=json sys/auth/cert/tune \
  | grep -E '"(default_lease_ttl|max_lease_ttl|token_type)"' || true

echo "== Trusted CA roles (names only) =="
if vault list -format=json auth/cert/certs | grep -q '"dev-web"'; then
  echo "[OK] cert role dev-web exists"
else
  echo "[FAIL] cert role dev-web missing"; exit 1
fi

echo "== Role dev-web metadata (constraints and TTLs; CA certificate not printed) =="
vault read -format=json auth/cert/certs/dev-web \
  | grep -E '"(display_name|allowed_common_names|allowed_uri_sans|required_extensions|token_policies|token_ttl|token_max_ttl|ocsp_enabled)"' || true

echo "== CRLs (if any are configured) =="
if vault list -format=json auth/cert/crls >/dev/null 2>&1; then
  vault list -format=json auth/cert/crls || true
else
  echo "[INFO] no CRLs configured"
fi

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in auth/cert/login auth/cert/certs/dev-web; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All auth/cert checks completed."
