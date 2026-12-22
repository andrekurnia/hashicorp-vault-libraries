#!/usr/bin/env bash
# token/verify.sh — read-only checks for the token example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in app-read-config token-role-deployer token-ops-auditor; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== Token role deployer (configuration only) =="
if vault read -format=json auth/token/roles/deployer >/dev/null 2>&1; then
  echo "[OK] token role deployer exists"
  vault read -format=json auth/token/roles/deployer \
    | grep -E '"(allowed_policies|disallowed_policies|orphan|renewable|token_type|token_explicit_max_ttl|token_num_uses|token_no_default_policy)"' || true
else
  echo "[FAIL] token role deployer missing"; exit 1
fi

echo "== KV v2 mount and metadata only (no values) =="
vault secrets list -format=json | grep -q '"secret/"' && echo "[OK] secret/ mount present" || { echo "[FAIL] secret/ mount missing"; exit 1; }
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Current token metadata (lookup-self: never prints the token ID or accessor) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|orphan|path)"' || true

echo "== Capability probes for the current token =="
for path in secret/data/app/config auth/token/create/deployer auth/token/accessors; do
  printf '  %-32s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Accessor listing (count only; accessors are not printed and sudo is required) =="
if vault list -format=json auth/token/accessors >/dev/null 2>&1; then
  n="$(vault list -format=json auth/token/accessors | grep -c '"' || true)"
  echo "[OK] auth/token/accessors listable (quoted lines returned: $n)"
else
  echo "[INFO] auth/token/accessors not listable with the current token (needs sudo); skipping."
fi

echo "All token checks completed."
