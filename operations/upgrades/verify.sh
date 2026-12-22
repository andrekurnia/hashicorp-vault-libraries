#!/usr/bin/env bash
# upgrades/verify.sh — read-only checks for the upgrades example.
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
  fail "Vault is sealed (unseal the node before/after an upgrade restart)"
fi
printf '%s\n' "$status_json" | grep -E '"(version|ha_enabled|cluster_name)"' || true

echo "== Policies =="
if policy_list="$(vault policy list 2>/dev/null)"; then
  for p in upgrade-operator ha-failover-operator; do
    if printf '%s\n' "$policy_list" | grep -qx "$p"; then
      ok "policy $p exists"
    else
      fail "policy $p missing (run: vault policy write $p ./policies/$p.hcl)"
    fi
  done
else
  echo "  (info: current token cannot list policies; run with an operator/root token to check policies)"
fi

echo "== Health (vault read sys/health) =="
health_json="$(vault read -format=json sys/health 2>/dev/null || true)"
if printf '%s' "$health_json" | grep -q '"sealed": *false'; then
  ok "sys/health reports sealed=false"
else
  fail "sys/health did not report sealed=false (sealed node, standby answering 429, or unreachable)"
fi
printf '%s\n' "$health_json" | grep -E '"(initialized|sealed|standby|version)"' || true

echo "== Seal status (vault read sys/seal-status) =="
seal_json="$(vault read -format=json sys/seal-status 2>/dev/null || true)"
if printf '%s' "$seal_json" | grep -q '"initialized": *true'; then
  ok "sys/seal-status reports initialized=true"
else
  fail "sys/seal-status unreachable or not initialized"
fi
printf '%s\n' "$seal_json" | grep -E '"(sealed|progress|version|type)"' || true

echo "== Version history (vault list sys/version-history; Vault 1.10+) =="
vh_json="$(vault list -format=json sys/version-history 2>/dev/null || true)"
if printf '%s' "$vh_json" | grep -q '"keys"'; then
  ok "sys/version-history is readable"
  printf '%s\n' "$vh_json" | grep -E '"(keys|previous_version|timestamp_installed|build_date)"' | head -8 || true
else
  echo "  (info: version history not readable; needs Vault 1.10.0+ and a token with list on sys/version-history)"
fi

echo "== Raft peers (vault operator raft list-peers; integrated storage only) =="
if peers_out="$(vault operator raft list-peers 2>&1)"; then
  ok "raft peer list is readable"
  printf '%s\n' "$peers_out" | head -12
else
  echo "  (info: raft peer list not available here; non-raft storage or token lacks access)"
fi

echo "== Capability probes for the current token =="
for path in sys/health sys/seal-status sys/version-history sys/step-down; do
  caps="$(vault token capabilities "$path" 2>/dev/null || echo '(unavailable)')"
  printf '  %-24s -> %s\n' "$path" "$caps"
done

echo "== Current token metadata (lookup-self) =="
vault token lookup -format=json 2>/dev/null \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

if [ "$failures" -gt 0 ]; then
  echo "upgrades verification finished with $failures failure(s)."
  exit 1
fi
echo "All upgrades checks passed."
