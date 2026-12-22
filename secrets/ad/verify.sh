#!/usr/bin/env bash
# ad/verify.sh — read-only checks for the ad example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
# Never calls ad/creds/*, so no managed password is requested or rotated.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version)"' || true

echo "== Policies =="
if vault policy read ad-creds-app >/dev/null 2>&1; then
  echo "[OK] policy ad-creds-app exists"
  vault policy read ad-creds-app | grep -E '^path |capabilities' || true
else
  echo "[FAIL] policy ad-creds-app missing (run examples/basic/README.md Step 3)"
fi

echo "== Active Directory secrets engine mount =="
if vault secrets list -format=json | grep -q '"ad/"'; then
  echo "[OK] ad/ mount present"
else
  echo "[FAIL] ad/ mount missing"
  exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^ad\//'

echo "== Directory config metadata (bindpass is never returned) =="
if vault read -format=json ad/config >/dev/null 2>&1; then
  echo "[OK] ad/config is present"
  vault read -format=json ad/config \
    | grep -E '"(binddn|url|userdn|upndomain|ttl|max_ttl|starttls|insecure_tls)"' || true
  echo "== Role configuration (no credentials) =="
  if vault read -format=json ad/roles/svc-billing >/dev/null 2>&1; then
    echo "[OK] ad/roles/svc-billing exists"
    vault read -format=json ad/roles/svc-billing \
      | grep -E '"(service_account_name|ttl|last_vault_rotation|password_last_set)"' || true
  else
    echo "[INFO] ad/roles/svc-billing not created yet (see examples/basic/README.md reference section)"
  fi
  echo "-- roles in mount --"
  vault list ad/roles 2>/dev/null || true
else
  echo "[INFO] ad/config not configured (expected on the local walkthrough; needs a reachable AD domain)"
fi

echo "== Capability probes for current token =="
for path in ad/creds/svc-billing ad/roles/svc-billing ad/config ad/rotate-root; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Current token metadata =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All ad checks completed."
