#!/usr/bin/env bash
# quotas/verify.sh — read-only checks for the quotas example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

failures=0
ok() { echo "[OK] $*"; }
fail() { echo "[FAIL] $*"; failures=$((failures + 1)); }

echo "== Vault status =="
status_json="$(vault status -format=json 2>/dev/null || true)"
if printf '%s' "$status_json" | grep -q '"initialized": *true'; then
  ok "Vault is initialized"
else
  fail "Vault is not initialized or not reachable at VAULT_ADDR"
fi
if printf '%s' "$status_json" | grep -q '"sealed": *false'; then
  ok "Vault is unsealed"
else
  fail "Vault is sealed"
fi
printf '%s\n' "$status_json" | grep -E '"(version|ha_enabled|cluster_name)"' || true

echo "== Policies =="
if policy_list="$(vault policy list 2>/dev/null)"; then
  for p in quota-admin quota-reader; do
    if printf '%s\n' "$policy_list" | grep -qx "$p"; then
      ok "policy $p exists"
    else
      fail "policy $p missing (run: vault policy write $p ./policies/$p.hcl)"
    fi
  done
else
  echo "  (info: current token cannot list policies; run with an operator/root token to check policies)"
fi

echo "== Quota configuration (sys/quotas/config) =="
cfg_json="$(vault read -format=json sys/quotas/config 2>/dev/null || true)"
if printf '%s' "$cfg_json" | grep -q '"enable_rate_limit_audit_logging"'; then
  ok "sys/quotas/config is readable"
  printf '%s\n' "$cfg_json" | grep -E '"(enable_rate_limit_audit_logging|enable_rate_limit_response_headers|rate_limit_exempt_paths|absolute_rate_limit_exempt_paths)"' || true
else
  fail "could not read sys/quotas/config (token needs read on sys/quotas/config)"
fi

echo "== Rate-limit quota rules (list + per-rule config) =="
rules_json="$(vault list -format=json sys/quotas/rate-limit 2>/dev/null || true)"
rule_names="$(printf '%s' "$rules_json" | grep -o '"[^"]*"' | tr -d '"' || true)"
if [ -z "$rule_names" ]; then
  echo "  (info: no rate-limit quota rules found; create one with vault write sys/quotas/rate-limit/<name> rate=... path=...)"
else
  count=0
  for name in $rule_names; do
    count=$((count + 1))
    rule_json="$(vault read -format=json "sys/quotas/rate-limit/$name" 2>/dev/null || true)"
    if printf '%s' "$rule_json" | grep -q '"rate"'; then
      ok "rate-limit rule $name readable"
      printf '%s\n' "$rule_json" | grep -E '"(rate|interval|block_interval|path|role|type)"' || true
    else
      fail "rate-limit rule $name could not be read"
    fi
  done
  ok "$count rate-limit quota rule(s) configured"
fi

echo "== Capability probes for the current token =="
for path in sys/quotas/config sys/quotas/rate-limit sys/quotas/rate-limit/global-rate; do
  caps="$(vault token capabilities "$path" 2>/dev/null || echo '(unavailable)')"
  printf '  %-34s -> %s\n' "$path" "$caps"
done

echo "== Current token metadata (lookup-self) =="
vault token lookup -format=json 2>/dev/null \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

if [ "$failures" -gt 0 ]; then
  echo "quotas verification finished with $failures failure(s)."
  exit 1
fi
echo "All quotas checks passed."
