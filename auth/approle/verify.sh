#!/usr/bin/env bash
# approle/verify.sh — read-only checks for the approle example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== AppRole auth mount =="
if vault auth list -format=json | grep -q '"approle/"'; then
  echo "[OK] approle/ auth mount present"
  vault auth list -format=json | grep -A 12 '"approle/"' | grep -E '"(type|default_lease_ttl|max_lease_ttl|accessor)"' || true
else
  echo "[FAIL] approle/ auth mount missing"; exit 1
fi

echo "== Policies present =="
for p in app-read-config approle-login secret-id-delivery; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== AppRole role app (configuration only) =="
if vault read -format=json auth/approle/role/app >/dev/null 2>&1; then
  echo "[OK] role app exists"
  vault read -format=json auth/approle/role/app \
    | grep -E '"(token_ttl|token_max_ttl|token_policies|token_type|token_num_uses|bind_secret_id|secret_id_num_uses|secret_id_ttl|secret_id_bound_cidrs)"' || true
else
  echo "[FAIL] role app missing"; exit 1
fi

echo "== Outstanding SecretID accessors for role app (count only; handles not printed) =="
if raw="$(vault list -format=json auth/approle/role/app/secret-id 2>/dev/null)"; then
  n="$(printf '%s\n' "$raw" | grep -c '"' || true)"
  echo "[OK] $n SecretID accessor(s) listed (values hidden)"
else
  echo "[INFO] no live SecretIDs for role app (or caller lacks list on the secret-id path)"
fi

echo "== KV v2 mount and metadata only (no values) =="
vault secrets list -format=json | grep -q '"secret/"' && echo "[OK] secret/ mount present" || { echo "[FAIL] secret/ mount missing"; exit 1; }
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Current token metadata (lookup-self: never prints the token ID or accessor) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|orphan|path)"' || true

echo "== Capability probes for the current token =="
for path in secret/data/app/config auth/approle/login auth/approle/role/app/role-id auth/approle/role/app/secret-id; do
  printf '  %-38s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All approle checks completed."
