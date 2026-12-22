#!/usr/bin/env bash
# identity/verify.sh — read-only checks for the identity example.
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
for policy in identity-admin identity-self-service; do
  if vault policy read "$policy" >/dev/null 2>&1; then
    echo "[OK] policy $policy exists"
  else
    echo "[FAIL] policy $policy missing (run examples/basic/README.md Step 3)"
  fi
done
if vault policy read identity-self-service 2>/dev/null | grep -q 'identity.entity.id'; then
  echo "[OK] identity-self-service contains identity-templated paths"
  vault policy read identity-self-service | grep -E '^path ' || true
fi

echo "== Built-in identity store =="
if vault secrets list -format=json | grep -q '"identity/"'; then
  echo "[OK] identity/ present in vault secrets list (built-in system backend; nothing to enable)"
else
  echo "[FAIL] identity/ store not reported by vault secrets list"
fi
vault secrets list -detailed | awk 'NR==1 || /^identity\//'

echo "== Entities (metadata only) =="
if vault list -format=json identity/entity/name >/dev/null 2>&1; then
  echo "-- entities in store --"
  vault list identity/entity/name 2>/dev/null || true
else
  echo "[INFO] no named entities yet (see examples/basic/README.md Step 5)"
fi
if vault read -format=json identity/entity/name/alice >/dev/null 2>&1; then
  echo "[OK] identity/entity/name/alice exists"
  vault read -format=json identity/entity/name/alice \
    | grep -E '"(id|name|policies|disabled|metadata|aliases)"' || true
else
  echo "[INFO] entity alice not created yet (see examples/basic/README.md Step 5)"
fi

echo "== Groups (membership and policies only) =="
if vault list -format=json identity/group/name >/dev/null 2>&1; then
  echo "-- groups in store --"
  vault list identity/group/name 2>/dev/null || true
else
  echo "[INFO] no named groups yet (see examples/basic/README.md Step 7)"
fi
for group in platform-team sso-engineering; do
  if vault read -format=json "identity/group/name/$group" >/dev/null 2>&1; then
    echo "[OK] identity/group/name/$group exists"
    vault read -format=json "identity/group/name/$group" \
      | grep -E '"(id|name|type|policies|member_entity_ids|member_group_ids)"' || true
  else
    echo "[INFO] group $group not created yet (see examples/basic/README.md Step 7)"
  fi
done

echo "== Auth mounts used by the example =="
vault auth list -detailed | awk 'NR==1 || /^userpass\//' || true

echo "== Capability probes for current token =="
ENTITY_ID="$(vault read -field=id identity/entity/name/alice 2>/dev/null || true)"
if [ -n "$ENTITY_ID" ]; then
  for path in \
    "identity/entity/id/$ENTITY_ID" \
    "secret/data/users/$ENTITY_ID/prefs" \
    "secret/data/users/someone-else/prefs"; do
    printf '  %-56s -> %s\n' "$path" "$(vault token capabilities "$path")"
  done
fi
for path in identity/entity/name/alice identity/group/name/platform-team; do
  printf '  %-56s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Current token metadata =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All identity checks completed."
