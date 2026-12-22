#!/usr/bin/env bash
# terraform/verify.sh — read-only checks for the terraform example.
# Never prints secret values: Vault reads (status, policy paths, mount tuning, AppRole
# role configuration, KV metadata), an optional capability probe that needs an explicit
# app token, and the two non-sensitive Terraform outputs. It never reads
# terraform.tfstate and never calls `terraform output` for a sensitive output.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="${TF_DIR:-$SCRIPT_DIR/config}"
RUNNER_POLICY="${RUNNER_POLICY:-terraform-app}"
APP_POLICY="${APP_POLICY:-app-read-config}"
KV_MOUNT="${KV_MOUNT:-kv-app}"
ROLE="${ROLE:-app}"

if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in "$RUNNER_POLICY" "$APP_POLICY"; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"
    exit 1
  fi
done

echo "== Runner policy $RUNNER_POLICY (paths and capabilities only) =="
vault policy read "$RUNNER_POLICY" | grep -E '^(path|  capabilities)' || true

echo "== Workload policy $APP_POLICY (paths and capabilities only) =="
vault policy read "$APP_POLICY" | grep -E '^(path|  capabilities)' || true

echo "== KV v2 mount $KV_MOUNT/ tuning and metadata only (no values) =="
if vault secrets list -format=json | grep -q "\"$KV_MOUNT/\""; then
  echo "[OK] mount $KV_MOUNT/ present"
  vault read -format=json "sys/mounts/$KV_MOUNT/tune" \
    | grep -E '"(default_lease_ttl|max_lease_ttl|force_no_cache)"' || true
  vault kv metadata get -format=json "$KV_MOUNT/app/config" \
    | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true
else
  echo "[FAIL] mount $KV_MOUNT/ missing (terraform apply has not run, or it targets another Vault)"
  exit 1
fi

echo "== AppRole auth mount and role $ROLE (configuration only, no secret ids) =="
if vault auth list -format=json | grep -q '"approle/"'; then
  echo "[OK] approle/ auth mount present"
else
  echo "[FAIL] approle/ auth mount missing"
  exit 1
fi
if vault read "auth/approle/role/$ROLE" >/dev/null 2>&1; then
  vault read -format=json "auth/approle/role/$ROLE" \
    | grep -E '"(token_policies|token_ttl|token_max_ttl|token_num_uses|secret_id_num_uses|secret_id_ttl|bind_secret_id)"' || true
else
  echo "[FAIL] approle role $ROLE missing"
  exit 1
fi

echo "== Capability probes for the workload policy =="
if [ -n "${APP_TOKEN:-}" ]; then
  # APP_TOKEN must be a token issued for the app-read-config policy (AppRole login).
  for path in \
    "$KV_MOUNT/data/app/config" \
    "$KV_MOUNT/metadata/app/config" \
    "$KV_MOUNT/metadata/app" \
    "sys/policies/acl/$APP_POLICY"; do
    printf '  %-40s -> %s\n' "$path" "$(VAULT_TOKEN="$APP_TOKEN" vault token capabilities "$path")"
  done
  echo "Expected: read, read, list, deny. A different answer means the policy drifted."
else
  echo "[SKIP] APP_TOKEN not set. To probe, issue a token for the workload role in your own"
  echo "       terminal (writes a secret_id), then re-run with APP_TOKEN exported:"
  echo "       vault write -f -field=secret_id auth/approle/role/$ROLE/secret-id"
fi

echo "== Terraform outputs (non-sensitive outputs only) =="
if command -v terraform >/dev/null 2>&1 && [ -f "$TF_DIR/terraform.tfstate" ]; then
  # -json keeps list outputs on one line; only the three non-sensitive outputs are read.
  for name in kv_mount_path app_role_name app_config_keys; do
    printf '  %s = %s\n' "$name" "$(terraform -chdir="$TF_DIR" output -json "$name" 2>/dev/null || echo '(not present)')"
  done
else
  echo "[SKIP] terraform CLI not installed or no state file in $TF_DIR"
fi

echo "All terraform checks completed."
