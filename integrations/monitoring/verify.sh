#!/usr/bin/env bash
# monitoring/verify.sh — read-only checks for the monitoring example.
# Never prints secret values or tokens: only status, policy text, TTLs, token
# metadata, an HTTP status code and a count of metric lines.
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

# 1. Seal state (read-only: sys/seal-status via the CLI).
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
else
  fail "Cannot read status from Vault at ${VAULT_ADDR} (is the server running and VAULT_ADDR correct?)"
fi

# 2. Scrape policy: least privilege, only the three intended paths.
if policy_text=$(vault policy read metrics-scraper 2>/dev/null); then
  if printf '%s\n' "$policy_text" | grep -q 'sys/metrics'; then
    ok "Policy metrics-scraper covers sys/metrics"
  else
    fail "Policy metrics-scraper does not reference sys/metrics"
  fi
  if printf '%s\n' "$policy_text" | grep -q 'sys/health'; then
    ok "Policy metrics-scraper covers sys/health"
  else
    fail "Policy metrics-scraper does not reference sys/health"
  fi
  if printf '%s\n' "$policy_text" | grep -q 'auth/token/renew-self'; then
    ok "Policy metrics-scraper allows token self-renewal"
  else
    fail "Policy metrics-scraper does not allow auth/token/renew-self"
  fi
  if printf '%s\n' "$policy_text" | grep -Eq '"(create|patch|delete|sudo|deny)"|"update"[^]]*sys/|secret/'; then
    fail "Policy metrics-scraper contains an unexpected capability or path"
  else
    ok "Policy metrics-scraper has no write, delete, sudo, deny or secret-path rule"
  fi
else
  fail "Cannot read policy metrics-scraper (upload it from policies/metrics-scraper.hcl with an operator token)"
fi

# 3. Policy is listed (name only, no rules printed).
if policy_list=$(vault policy list 2>/dev/null); then
  if printf '%s\n' "$policy_list" | grep -qx 'metrics-scraper'; then
    ok "Policy metrics-scraper is present in the policy list"
  else
    fail "Policy metrics-scraper is not in the policy list"
  fi
else
  fail "Cannot list policies"
fi

# 4. Current token metadata only: never print the token or secret data.
if token_json=$(vault token lookup -format=json 2>/dev/null); then
  ok "Current token metadata:"
  printf '%s\n' "$token_json" | grep -E '"(policies|ttl|expire_time|renewable|period)"' | sed 's/^/       /' || true
  if printf '%s\n' "$token_json" | grep -q '"metrics-scraper"'; then
    ok "Current token is bound to the metrics-scraper policy"
  else
    echo "[INFO] Current token is not the scrape token (for example an operator token); that is fine for these checks."
  fi
else
  fail "Cannot look up the current token (is VAULT_TOKEN exported?)"
fi

# 5. Authenticated metrics scrape: HTTP 200 and at least one vault_core_unsealed line.
#    Metrics are aggregate numbers, not secret values; the body is never printed.
if command -v curl >/dev/null 2>&1; then
  scrape_code=$(curl -s -o /dev/null -w '%{http_code}' \
    -H "X-Vault-Token: ${VAULT_TOKEN:-}" \
    "${VAULT_ADDR}/v1/sys/metrics?format=prometheus" 2>/dev/null || true)
  if [ "$scrape_code" = "200" ]; then
    ok "GET /v1/sys/metrics?format=prometheus returned HTTP 200"
  else
    fail "GET /v1/sys/metrics?format=prometheus returned HTTP ${scrape_code:-000} (expected 200; check VAULT_ADDR, TLS and the token)"
  fi
  metric_count=$(curl -s -H "X-Vault-Token: ${VAULT_TOKEN:-}" \
    "${VAULT_ADDR}/v1/sys/metrics?format=prometheus" 2>/dev/null | grep -c '^vault_core_unsealed' || true)
  if [ "${metric_count:-0}" -ge 1 ]; then
    ok "Metrics body contains vault_core_unsealed (${metric_count} sample line(s))"
  else
    fail "Metrics body has no vault_core_unsealed sample (is prometheus_retention_time set to a non-zero value, and are you querying the active node?)"
  fi
else
  skip "curl not installed; cannot test the HTTP metrics scrape"
fi

# 6. Health endpoint answers (read-only).
if health_code=$(curl -s -o /dev/null -w '%{http_code}' "${VAULT_ADDR}/v1/sys/health" 2>/dev/null || true); then
  case "$health_code" in
    200) ok "GET /v1/sys/health returned 200 (active and unsealed)" ;;
    429) echo "[INFO] GET /v1/sys/health returned 429: this node is in standby (healthy, but scrape the active node for metrics)" ;;
    472|473) fail "GET /v1/sys/health returned ${health_code}: node is sealed or uninitialized" ;;
    *)   fail "GET /v1/sys/health returned HTTP ${health_code:-000}" ;;
  esac
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "RESULT: all checks passed"
else
  echo "RESULT: ${failures} check(s) failed"
  exit 1
fi
