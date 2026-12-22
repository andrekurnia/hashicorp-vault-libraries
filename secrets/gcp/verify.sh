#!/usr/bin/env bash
# gcp/verify.sh — read-only checks for the gcp example.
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
for policy in gcp-access-token-app gcp-sa-key-app; do
  if vault policy read "$policy" >/dev/null 2>&1; then
    echo "[OK] policy $policy exists"
    vault policy read "$policy" | grep -E '^path |capabilities' || true
  else
    echo "[FAIL] policy $policy missing (run examples/basic/README.md Steps 3-4)"
  fi
done

echo "== GCP secrets engine mount =="
if vault secrets list -format=json | grep -q '"gcp/"'; then
  echo "[OK] gcp/ mount present"
else
  echo "[FAIL] gcp/ mount missing"
  exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^gcp\//'

echo "== Root config metadata (credentials are never returned) =="
if vault read -format=json gcp/config >/dev/null 2>&1; then
  echo "[OK] gcp/config readable"
  vault read -format=json gcp/config | grep -E '"(ttl|max_ttl)"' || true

  echo "== Roleset configuration (no keys or tokens) =="
  for roleset in app-token app-key; do
    if vault read -format=json "gcp/roleset/$roleset" >/dev/null 2>&1; then
      echo "[OK] gcp/roleset/$roleset exists"
      vault read -format=json "gcp/roleset/$roleset" \
        | grep -E '"(secret_type|service_account_email|service_account_project|token_scopes)"' || true
    else
      echo "[INFO] gcp/roleset/$roleset not created yet (see examples/basic/README.md reference section)"
    fi
  done
  echo "-- rolesets in mount --"
  vault list gcp/rolesets 2>/dev/null || true
else
  echo "[INFO] gcp/config not configured (expected on the local walkthrough; needs a non-production GCP project)"
fi

echo "== Capability probes for current token =="
for path in gcp/roleset/app-token/token gcp/roleset/app-key/key gcp/roleset/app-token gcp/config; do
  printf '  %-30s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Current token metadata =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All gcp checks completed."
