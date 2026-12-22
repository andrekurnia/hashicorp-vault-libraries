#!/usr/bin/env bash
# ldap/verify.sh — read-only checks for the ldap example.
# Never prints secret values (bindpass, binddn, tokens): only status, metadata, TTLs and mappings.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== LDAP auth mount =="
if vault auth list -format=json | grep -q '"ldap/"'; then
  echo "[OK] ldap/ auth mount present"
  vault auth list -format=json | grep -A 12 '"ldap/"' | grep -E '"(type|default_lease_ttl|max_lease_ttl|accessor)"' || true
else
  echo "[FAIL] ldap/ auth mount missing"; exit 1
fi

echo "== Policies present =="
for p in ldap-readonly-app ldap-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== LDAP auth config (safe fields only; bindpass and binddn are never printed) =="
if cfg="$(vault read -format=json auth/ldap/config 2>/dev/null)"; then
  if printf '%s' "$cfg" | grep -q '"url": "[^"]'; then
    echo "[OK] auth/ldap/config is set"
    printf '%s' "$cfg" \
      | grep -E '"(url|userdn|userattr|groupdn|groupattr|groupfilter|upndomain|discoverdn|starttls|insecure_tls|connection_timeout|request_timeout|dereference_aliases|use_token_groups|anonymous_group_search|token_ttl|token_max_ttl|token_type)"' || true
  else
    echo "[INFO] auth/ldap/config exists but has no url yet"
  fi
else
  echo "[INFO] auth/ldap/config not written yet (requires a reachable LDAP directory)"
fi

echo "== LDAP group mapping vault-readonly =="
if vault read -format=json auth/ldap/groups/vault-readonly >/dev/null 2>&1; then
  echo "[OK] group mapping vault-readonly exists"
  vault read -format=json auth/ldap/groups/vault-readonly | grep -E '"policies"' || true
else
  echo "[FAIL] group mapping vault-readonly missing"; exit 1
fi

echo "== LDAP user mapping alice =="
if vault read -format=json auth/ldap/users/alice >/dev/null 2>&1; then
  echo "[OK] user mapping alice exists"
  vault read -format=json auth/ldap/users/alice | grep -E '"(policies|groups)"' || true
else
  echo "[FAIL] user mapping alice missing"; exit 1
fi

echo "== KV v2 mount and metadata only (no values) =="
if vault secrets list -format=json | grep -q '"secret/"'; then
  echo "[OK] secret/ mount present"
else
  echo "[FAIL] secret/ mount missing"; exit 1
fi
vault kv metadata get -format=json secret/team/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Current token metadata (lookup-self: never prints the token ID or accessor) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|orphan|path)"' || true

echo "== Capability probes for the current token =="
for path in secret/data/team/app/config auth/ldap/groups/vault-readonly auth/ldap/config auth/ldap/login/alice; do
  printf '  %-38s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All ldap checks completed."
