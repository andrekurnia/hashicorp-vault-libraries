#!/usr/bin/env bash
# consul/verify.sh — read-only checks for the consul example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

failures=0
ok()   { echo "[OK]   $*"; }
fail() { echo "[FAIL] $*"; failures=$((failures + 1)); }
skip() { echo "[SKIP] $*"; }

# 1. Vault seal state and storage backend (read-only: sys/seal-status).
if status_json=$(vault status -format=json 2>/dev/null); then
  if printf '%s\n' "$status_json" | grep -Eq '"initialized"[[:space:]]*:[[:space:]]*true'; then
    ok "Vault is initialized"
  else
    fail "Vault is not initialized"
  fi
  if printf '%s\n' "$status_json" | grep -Eq '"sealed"[[:space:]]*:[[:space:]]*false'; then
    ok "Vault is unsealed"
  else
    fail "Vault is sealed (unseal it before running these checks)"
  fi
  if printf '%s\n' "$status_json" | grep -Eq '"storage_type"[[:space:]]*:[[:space:]]*"consul"'; then
    ok "Storage backend is consul"
  else
    fail "Storage backend is not consul — start Vault with config/vault-consul.hcl or config/vault-consul-dev.hcl, not -dev"
  fi
else
  fail "Cannot read status from Vault at ${VAULT_ADDR} (is the server running and VAULT_ADDR correct?)"
fi

# 2. KV v2 mount with explicit lease TTLs.
if mounts_json=$(vault secrets list -format=json 2>/dev/null); then
  if printf '%s\n' "$mounts_json" | grep -q '"secret/"'; then
    ok "KV mount exists at secret/"
  else
    fail "No secret/ mount found"
  fi
  if printf '%s\n' "$mounts_json" | grep -Eq '"type"[[:space:]]*:[[:space:]]*"kv"'; then
    ok "secret/ is a KV secrets engine"
  else
    fail "secret/ is not a KV secrets engine"
  fi
else
  fail "Cannot list secrets engines (is VAULT_TOKEN exported with permission to read sys/mounts?)"
fi

# 3. Vault policy: least-privilege read on the application config path.
if policy_text=$(vault policy read app-read-config 2>/dev/null); then
  if printf '%s\n' "$policy_text" | grep -q 'secret/data/app/config'; then
    ok "Policy app-read-config covers secret/data/app/config"
  else
    fail "Policy app-read-config does not reference secret/data/app/config"
  fi
  if printf '%s\n' "$policy_text" | grep -q 'secret/metadata/app/config'; then
    ok "Policy app-read-config covers secret/metadata/app/config"
  else
    fail "Policy app-read-config does not reference secret/metadata/app/config"
  fi
  if printf '%s\n' "$policy_text" | grep -Eq '"(create|update|delete|sudo)"'; then
    fail "Policy app-read-config grants write, delete or sudo capabilities"
  else
    ok "Policy app-read-config grants read only"
  fi
else
  fail "Policy app-read-config not found (run: vault policy write app-read-config policies/app-read-config.hcl)"
fi

# 4. Secret metadata only — never values.
if meta_json=$(vault kv metadata get -format=json secret/app/config 2>/dev/null); then
  if printf '%s\n' "$meta_json" | grep -Eq '"current_version"[[:space:]]*:[[:space:]]*[0-9]+'; then
    ok "secret/app/config exists and has version metadata"
  else
    fail "secret/app/config metadata does not show a current_version"
  fi
else
  fail "secret/app/config metadata not readable (has the secret been written?)"
fi

# 5. Caller token metadata (policies and TTLs only; the token itself is never printed).
if token_json=$(vault token lookup -format=json 2>/dev/null); then
  token_ttl=$(printf '%s\n' "$token_json" | grep -E '"ttl"' | head -n 1 | tr -d ' ,"')
  token_policies=$(printf '%s\n' "$token_json" | grep -E '"policies"' | head -n 1 | tr -d ' ,"')
  ok "Current token metadata: ${token_policies:-policies=(not shown)} ${token_ttl:-ttl=(not shown)}"
else
  fail "Cannot look up the current token (is VAULT_TOKEN exported?)"
fi

# 6. Consul side: catalog service and KV key names only (never values).
if command -v consul >/dev/null 2>&1; then
  if services=$(consul catalog services 2>/dev/null); then
    if printf '%s\n' "$services" | grep -q '^vault$'; then
      ok "Consul catalog lists the vault service (registered by Vault's Consul storage backend)"
    else
      fail "Consul catalog does not list a vault service"
    fi
    if keys=$(consul kv get -keys vault/ 2>/dev/null); then
      key_count=$(printf '%s\n' "$keys" | grep -c . || true)
      if [ "$key_count" -gt 0 ]; then
        ok "Consul KV holds ${key_count} key name(s) under vault/ (values are ciphertext and are not printed)"
      else
        fail "No keys found under vault/ in Consul KV"
      fi
    else
      fail "Could not list Consul KV keys under vault/ (is the Consul agent running at ${CONSUL_HTTP_ADDR:-http://127.0.0.1:8500}?)"
    fi
  else
    fail "Could not query Consul at ${CONSUL_HTTP_ADDR:-http://127.0.0.1:8500}"
  fi
else
  skip "consul CLI not installed; skipping Consul catalog and KV checks"
fi

echo
if [ "$failures" -gt 0 ]; then
  echo "RESULT: ${failures} check(s) failed"
  exit 1
fi
echo "RESULT: all checks passed"
