#!/usr/bin/env bash
# hcp-vault/verify.sh — read-only checks for an HCP Vault Dedicated cluster.
# Never prints secret values: only status, metadata, TTLs and token metadata.
# Run it from the top-level `admin` scope (set the VAULT_NAMESPACE environment
# variable to admin in this shell before running) with a token that can read
# policies and mounts (the HCP portal admin token works; the 15-minute
# application token cannot read policies and will report [FAIL] lines).
# Every check below is an ordinary read operation; if your tier restricts one,
# the [FAIL] line shows Vault's own error message.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200 first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

failures=0
ok()   { echo "[OK]   $*"; }
fail() { echo "[FAIL] $*"; failures=$((failures + 1)); }

# 1. Cluster seal state (managed auto-unseal: Sealed should always be false).
if status_json=$(vault status -format=json 2>/dev/null); then
  if printf '%s\n' "$status_json" | grep -Eq '"initialized"[[:space:]]*:[[:space:]]*true'; then
    ok "Cluster is initialized"
  else
    fail "Cluster is not initialized"
  fi
  if printf '%s\n' "$status_json" | grep -Eq '"sealed"[[:space:]]*:[[:space:]]*false'; then
    ok "Cluster is unsealed"
  else
    fail "Cluster is sealed — on HCP Vault Dedicated sealing is managed by HashiCorp; open a support ticket"
  fi
else
  fail "Cannot read status from ${VAULT_ADDR} (check the endpoint URL, the IP allow list and the admin scope selection)"
fi

# 2. KV v2 mount at secret/.
if mounts_json=$(vault secrets list -format=json 2>/dev/null); then
  if printf '%s\n' "$mounts_json" | grep -q '"secret/"'; then
    ok "KV mount exists at secret/"
  else
    fail "No secret/ mount found (run config/app-setup.sh or vault secrets enable -path=secret -version=2 kv)"
  fi
  if printf '%s\n' "$mounts_json" | grep -Eq '"type"[[:space:]]*:[[:space:]]*"kv"'; then
    ok "secret/ is a KV secrets engine"
  else
    fail "secret/ is not a KV secrets engine"
  fi
  if printf '%s\n' "$mounts_json" | grep -Eq '"version"[[:space:]]*:[[:space:]]*"2"'; then
    ok "secret/ runs KV version 2"
  else
    fail "secret/ is not KV version 2"
  fi
else
  fail "Cannot list secrets engines (does the current token have permission to read sys/mounts?)"
fi

# 3. Least-privilege application policy.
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
  if printf '%s\n' "$policy_text" | grep -Eq '"(create|update|patch|delete|sudo)"'; then
    fail "Policy app-read-config grants a write, delete or privileged capability"
  else
    ok "Policy app-read-config grants no write, delete or privileged capability"
  fi
else
  fail "Cannot read policy app-read-config (upload it with config/app-setup.sh, or use a token allowed to read policies)"
fi

# 4. Policy is listed (name only, no rules printed).
if policy_list=$(vault policy list 2>/dev/null); then
  if printf '%s\n' "$policy_list" | grep -qx 'app-read-config'; then
    ok "Policy app-read-config is present in the policy list"
  else
    fail "Policy app-read-config is not in the policy list"
  fi
else
  fail "Cannot list policies"
fi

# 5. Secret metadata only: current_version must be a number. Values are never read or printed.
if meta_json=$(vault kv metadata get -format=json secret/app/config 2>/dev/null); then
  if printf '%s\n' "$meta_json" | grep -Eq '"current_version"[[:space:]]*:[[:space:]]*[0-9]+'; then
    ok "secret/app/config exists with version metadata (values not shown)"
  else
    fail "secret/app/config has no current_version metadata (write it with vault kv put secret/app/config ...)"
  fi
else
  fail "Cannot read metadata for secret/app/config"
fi

# 6. Current token metadata only: never print the token or secret data.
if token_json=$(vault token lookup -format=json 2>/dev/null); then
  ok "Current token metadata:"
  printf '%s\n' "$token_json" | grep -E '"(policies|ttl|expire_time|renewable)"' | sed 's/^/       /' || true
else
  fail "Cannot look up the current token (is VAULT_TOKEN exported?)"
fi

# 7. Audit logging is managed by HCP: check the portal or Terraform audit_log_config.
echo "[INFO] Audit logging on HCP Vault Dedicated is enabled by default and streamed through the HCP portal (or Terraform audit_log_config); verify the streaming target there."

echo
if [ "$failures" -eq 0 ]; then
  echo "RESULT: all checks passed"
else
  echo "RESULT: ${failures} check(s) failed"
  exit 1
fi
