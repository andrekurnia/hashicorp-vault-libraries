#!/usr/bin/env bash
# auth/aws/verify.sh — read-only checks for the AWS auth example.
# Never prints secret values: only status, metadata, TTLs, selected config fields and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in aws-login aws-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== aws auth mount =="
if vault auth list -format=json | grep -q '"aws/"'; then
  echo "[OK] auth/aws/ mount present"
else
  echo "[FAIL] auth/aws/ mount missing"; exit 1
fi
vault auth list -detailed | awk 'NR==1 || /^aws\//'

echo "== Mount tune (TTLs) =="
vault read -format=json sys/auth/aws/tune \
  | grep -E '"(default_lease_ttl|max_lease_ttl|token_type)"' || true

echo "== Client config (selected fields; no secret key material) =="
if vault read -format=json auth/aws/config/client >/dev/null 2>&1; then
  vault read -format=json auth/aws/config/client \
    | grep -E '"(iam_server_id_header_value|sts_region|sts_endpoint|iam_endpoint|endpoint)"' || true
  if vault read -format=json auth/aws/config/client | grep -q '"iam_server_id_header_value": "[^"]'; then
    echo "[OK] iam_server_id_header_value is set"
  else
    echo "[FAIL] iam_server_id_header_value is not set"; exit 1
  fi
else
  echo "[FAIL] auth/aws/config/client not readable (was Step 4 run?)"; exit 1
fi

echo "== Roles (names only) =="
if vault list -format=json auth/aws/roles | grep -q '"dev-role"'; then
  echo "[OK] aws role dev-role exists"
else
  echo "[FAIL] aws role dev-role missing"; exit 1
fi

echo "== Role dev-role metadata (constraints and TTLs) =="
vault read -format=json auth/aws/role/dev-role \
  | grep -E '"(auth_type|bound_iam_principal_arn|resolve_aws_unique_ids|token_policies|token_ttl|token_max_ttl)"' || true

echo "== Cross-account STS roles (if any) =="
if vault list -format=json auth/aws/config/sts >/dev/null 2>&1; then
  vault list -format=json auth/aws/config/sts || true
else
  echo "[INFO] no cross-account STS roles configured"
fi

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in auth/aws/login auth/aws/role/dev-role; do
  printf '  %-28s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All auth/aws checks completed."
