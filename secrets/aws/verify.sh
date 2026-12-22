#!/usr/bin/env bash
# aws/verify.sh — read-only checks for the aws example.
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
if vault policy read aws-creds-app >/dev/null 2>&1; then
  echo "[OK] policy aws-creds-app exists"
  vault policy read aws-creds-app | grep -E '^path |capabilities' || true
else
  echo "[FAIL] policy aws-creds-app missing (run examples/basic/README.md Steps 3-4)"
fi

echo "== AWS secrets engine mount =="
if vault secrets list -format=json | grep -q '"aws/"'; then
  echo "[OK] aws/ mount present"
else
  echo "[FAIL] aws/ mount missing"
  exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^aws\//'

echo "== Lease configuration (no credentials) =="
if vault read -format=json aws/config/lease >/dev/null 2>&1; then
  vault read -format=json aws/config/lease | grep -E '"(lease|lease_max)"' || true
else
  echo "[INFO] aws/config/lease not set (optional; see examples/basic/README.md Step 5)"
fi

echo "== Role configuration (no credentials) =="
if vault read -format=json aws/roles/app-readonly >/dev/null 2>&1; then
  echo "[OK] aws/roles/app-readonly exists"
  vault read -format=json aws/roles/app-readonly \
    | grep -E '"(credential_type|role_arns|default_sts_ttl|max_sts_ttl)"' || true
else
  echo "[INFO] aws/roles/app-readonly not created yet (see examples/basic/README.md Step 6)"
fi
if vault read -format=json aws/roles/app-iam-user >/dev/null 2>&1; then
  echo "[OK] aws/roles/app-iam-user exists"
  vault read -format=json aws/roles/app-iam-user \
    | grep -E '"(credential_type|user_path|default_sts_ttl|max_sts_ttl)"' || true
fi
echo "-- roles in mount --"
vault list aws/roles 2>/dev/null || true

echo "== Root config metadata (secret_key is never returned) =="
if vault read -format=json aws/config/root >/dev/null 2>&1; then
  echo "[OK] aws/config/root configured"
  vault read -format=json aws/config/root | grep -E '"(access_key|region)"' || true
else
  echo "[INFO] aws/config/root not configured (expected on the local walkthrough; needs a non-production AWS account)"
fi

echo "== Capability probes for current token =="
for path in aws/creds/app-readonly aws/roles/app-readonly aws/config/root; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Current token metadata =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All aws checks completed."
