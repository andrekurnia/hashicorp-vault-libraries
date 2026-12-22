#!/usr/bin/env bash
# kubernetes/verify.sh — read-only checks for the kubernetes example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Kubernetes auth mount =="
if vault auth list -format=json | grep -q '"kubernetes/"'; then
  echo "[OK] kubernetes/ auth mount present"
  vault auth list -format=json | grep -A 12 '"kubernetes/"' | grep -E '"(type|default_lease_ttl|max_lease_ttl|accessor)"' || true
else
  echo "[FAIL] kubernetes/ auth mount missing"; exit 1
fi

echo "== Policies present =="
for p in app-read-config kubernetes-login; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== Kubernetes auth config (non-sensitive fields only; CA PEM and reviewer JWT never printed) =="
if vault read -format=json auth/kubernetes/config >/dev/null 2>&1; then
  echo "[OK] auth/kubernetes/config is set"
  vault read -format=json auth/kubernetes/config \
    | grep -E '"(kubernetes_host|disable_local_ca_jwt|token_reviewer_jwt_set|disable_iss_validation)"' || true
else
  echo "[FAIL] auth/kubernetes/config missing"; exit 1
fi

echo "== Kubernetes role app (configuration only) =="
if vault read -format=json auth/kubernetes/role/app >/dev/null 2>&1; then
  echo "[OK] role app exists"
  vault read -format=json auth/kubernetes/role/app \
    | grep -E '"(bound_service_account_names|bound_service_account_namespaces|audience|token_policies|token_ttl|token_max_ttl|token_type|alias_name_source)"' || true
else
  echo "[FAIL] role app missing"; exit 1
fi

echo "== KV v2 mount and metadata only (no values) =="
vault secrets list -format=json | grep -q '"secret/"' && echo "[OK] secret/ mount present" || { echo "[FAIL] secret/ mount missing"; exit 1; }
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Current token metadata (lookup-self: never prints the token ID or accessor) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|orphan|path)"' || true

echo "== Capability probes for the current token =="
for path in secret/data/app/config auth/kubernetes/login auth/kubernetes/role/app auth/kubernetes/config; do
  printf '  %-34s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All kubernetes checks completed."
