#!/usr/bin/env bash
# telemetry/verify.sh — read-only checks for the telemetry example.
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
  fail "Vault is sealed (sealed nodes export no metrics)"
fi
printf '%s\n' "$status_json" | grep -E '"(version|ha_enabled|cluster_name)"' || true

echo "== Policy metrics-reader =="
if policy_list="$(vault policy list 2>/dev/null)"; then
  if printf '%s\n' "$policy_list" | grep -qx "metrics-reader"; then
    ok "policy metrics-reader exists"
  else
    fail "policy metrics-reader missing (run: vault policy write metrics-reader ./policies/metrics-reader.hcl)"
  fi
else
  echo "  (info: current token cannot list policies; run with an operator/root token to check the policy)"
fi

echo "== Health endpoint (vault read sys/health) =="
health_json="$(vault read -format=json sys/health 2>/dev/null || true)"
if printf '%s' "$health_json" | grep -q '"sealed": *false'; then
  ok "sys/health reports sealed=false"
else
  fail "sys/health did not report sealed=false (sealed node, standby answering 429, or unreachable)"
fi
printf '%s\n' "$health_json" | grep -E '"(initialized|sealed|standby|version|cluster_name)"' || true

echo "== Seal status (vault read sys/seal-status) =="
seal_json="$(vault read -format=json sys/seal-status 2>/dev/null || true)"
if printf '%s' "$seal_json" | grep -q '"initialized": *true'; then
  ok "sys/seal-status reports initialized=true"
else
  fail "sys/seal-status unreachable or not initialized"
fi
printf '%s\n' "$seal_json" | grep -E '"(sealed|progress|n|t|version|type)"' || true

echo "== Metrics endpoint (read-only GET /v1/sys/metrics?format=prometheus) =="
metrics=""
if command -v curl >/dev/null 2>&1 && [ -n "${VAULT_TOKEN:-}" ]; then
  metrics="$(curl -sS -m 20 -H "X-Vault-Token: ${VAULT_TOKEN}" \
    "${VAULT_ADDR%/}/v1/sys/metrics?format=prometheus" 2>/dev/null || true)"
fi
if [ -z "$metrics" ]; then
  # Fallback: the CLI returns the default JSON format; names appear with dots there.
  metrics="$(vault read sys/metrics 2>/dev/null || true)"
fi
for pair in "core_unsealed:core[._]unsealed" "core_active:core[._]active" "expire_num_leases:expire[._]num_leases" "token_count:token[._]count"; do
  label="${pair%%:*}"
  pattern="${pair#*:}"
  if printf '%s\n' "$metrics" | grep -qE "vault[._]${pattern}"; then
    ok "metric vault.${label} is exported"
  else
    fail "metric vault.${label} not found in sys/metrics output"
  fi
done
if printf '%s\n' "$metrics" | grep -qE '^# HELP vault_'; then
  ok "response is Prometheus exposition format (HELP/TYPE lines present)"
  printf '%s\n' "$metrics" | grep -E '^vault_core_(unsealed|active)|^vault_expire_num_leases|^vault_token_count' | head -5 || true
fi

echo "== Capability probes for the current token =="
for path in sys/metrics sys/health sys/seal-status; do
  caps="$(vault token capabilities "$path" 2>/dev/null || echo '(unavailable)')"
  printf '  %-18s -> %s\n' "$path" "$caps"
done

echo "== Current token metadata (lookup-self) =="
vault token lookup -format=json 2>/dev/null \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

if [ "$failures" -gt 0 ]; then
  echo "telemetry verification finished with $failures failure(s)."
  exit 1
fi
echo "All telemetry checks passed."
