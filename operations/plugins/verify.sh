#!/usr/bin/env bash
# plugins/verify.sh — read-only checks for the plugins example.
# Never prints secret values: only catalog metadata, policy names, mount names and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

failures=0
ok() { echo "[OK] $*"; }
fail() { echo "[FAIL] $*"; failures=$((failures + 1)); }

echo "== Vault status (vault status -format=json) =="
status_json="$(vault status -format=json 2>/dev/null || true)"
if printf '%s' "$status_json" | grep -q '"initialized": *true'; then
  ok "Vault is initialized"
else
  fail "Vault is not initialized or not reachable at VAULT_ADDR"
fi
if printf '%s' "$status_json" | grep -q '"sealed": *false'; then
  ok "Vault is unsealed"
else
  fail "Vault is sealed (the plugin catalog cannot be read)"
fi
printf '%s\n' "$status_json" | grep -E '"(version|ha_enabled|cluster_name)"' || true

echo "== Plugin catalog: secret =="
if secret_plugins="$(vault plugin list secret 2>/dev/null)"; then
  count="$(printf '%s\n' "$secret_plugins" | awk 'NF && $1 != "Name" {n++} END {print n+0}')"
  ok "secret plugin catalog is readable (${count} entries)"
  printf '%s\n' "$secret_plugins" | sed 's/^/  /'
  if printf '%s\n' "$secret_plugins" | awk '{print $1}' | grep -qx "kv"; then
    ok "builtin plugin kv is present in the secret catalog"
  else
    fail "builtin plugin kv not found in vault plugin list secret"
  fi
else
  fail "cannot list secret plugin catalog (token needs list on sys/plugins/catalog/*)"
fi

echo "== Plugin catalog: auth and database =="
for plugin_type in auth database; do
  if vault plugin list "${plugin_type}" >/dev/null 2>&1; then
    ok "${plugin_type} plugin catalog is readable"
  else
    fail "cannot list ${plugin_type} plugin catalog (token needs list on sys/plugins/catalog/*)"
  fi
done

echo "== Builtin catalog entry (vault plugin info secret kv) =="
if info_out="$(vault plugin info secret kv 2>/dev/null)"; then
  ok "plugin catalog entries can be inspected (read + sudo on sys/plugins/catalog/*)"
  printf '%s\n' "$info_out" | grep -E '(^|[[:space:]])(name|version|builtin|type)([[:space:]]|$)' | head -8 || true
else
  echo "  (info: current token cannot read sys/plugins/catalog/secret/kv; vault plugin info needs read + sudo)"
fi

echo "== Mounted secrets engines (vault secrets list -detailed) =="
if mounts="$(vault secrets list -detailed 2>/dev/null)"; then
  ok "secrets engine list is readable"
  printf '%s\n' "$mounts" | awk 'NR==1 || $1 ~ /\// {print "  " $1 " " $2}' | head -20 || true
else
  fail "cannot list secrets engines (token needs read on sys/mounts)"
fi

echo "== Policy plugin-admin =="
if policy_list="$(vault policy list 2>/dev/null)"; then
  if printf '%s\n' "$policy_list" | grep -qx "plugin-admin"; then
    ok "policy plugin-admin exists"
  else
    fail "policy plugin-admin missing (run: vault policy write plugin-admin ../../policies/plugin-admin.hcl)"
  fi
else
  echo "  (info: current token cannot list policies; run with an operator/root token to check the policy)"
fi

echo "== Capability probes for the current token =="
for path in sys/plugins/catalog sys/plugins/catalog/secret sys/plugins/catalog/secret/kv sys/plugins/reload/backend; do
  caps="$(vault token capabilities "$path" 2>/dev/null || echo '(unavailable)')"
  printf '  %-40s -> %s\n' "$path" "$caps"
done

echo "== Current token metadata (lookup-self) =="
vault token lookup -format=json 2>/dev/null \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

if [ "$failures" -gt 0 ]; then
  echo "plugins verification finished with $failures failure(s)."
  exit 1
fi
echo "All plugins checks passed."
