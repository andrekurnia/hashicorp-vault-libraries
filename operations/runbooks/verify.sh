#!/usr/bin/env bash
# runbooks/verify.sh — read-only checks for the runbooks example.
# Never prints secret values: only status flags, seal counts, policy names,
# lease counts, capability probes and token metadata.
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
  fail "Vault is sealed (runbook: config/runbooks/seal-unseal.md)"
fi
printf '%s\n' "$status_json" | grep -E '"(version|ha_enabled|cluster_name)"' || true

echo "== Health (vault read sys/health) =="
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

echo "== Raft peers (vault operator raft list-peers) =="
if peers_out="$(vault operator raft list-peers 2>/dev/null)"; then
  peer_rows="$(printf '%s\n' "$peers_out" | awk 'NR>2 && NF {n++} END {print n+0}')"
  ok "raft peer list is readable (${peer_rows} peer row(s) after the header)"
  printf '%s\n' "$peers_out" | head -12 | sed 's/^/  /' || true
else
  echo "  (info: raft list-peers unavailable on this server — expected for a dev server or a non-Raft backend)"
fi

echo "== Audit devices (vault audit list; needs read + sudo on sys/audit) =="
if audit_json="$(vault audit list -format=json 2>/dev/null)"; then
  devices="$(printf '%s' "$audit_json" | grep -oE '"[^"]*/"[[:space:]]*:' | wc -l | tr -d ' ' || true)"
  if [ "$devices" -ge 1 ]; then
    ok "audit device listing is readable (${devices} device(s) enabled)"
  else
    echo "  (info: audit device listing is readable, but no audit devices are enabled — expected on a dev server)"
  fi
else
  echo "  (info: token cannot list audit devices; needs read + sudo on sys/audit — use the incident-responder or operator token)"
fi

echo "== Token leases under auth/token/create/ (vault list sys/leases/lookup/...) =="
if lease_list="$(vault list -format=json sys/leases/lookup/auth/token/create/ 2>/dev/null)"; then
  lease_count="$(printf '%s' "$lease_list" | grep -oE '"[^"]+"' | wc -l | tr -d ' ' || true)"
  ok "lease listing under auth/token/create/ succeeded (${lease_count} entr(ies) listed)"
else
  echo "  (info: cannot list leases under auth/token/create/; needs list on sys/leases/lookup/* or the token may have no leases)"
fi

echo "== Policy incident-responder =="
if policy_list="$(vault policy list 2>/dev/null)"; then
  if printf '%s\n' "$policy_list" | grep -qx "incident-responder"; then
    ok "policy incident-responder exists"
  else
    fail "policy incident-responder missing (run: vault policy write incident-responder ../../policies/incident-responder.hcl)"
  fi
else
  echo "  (info: current token cannot list policies; run with an operator/root token to check the policy)"
fi

echo "== Capability probes for the current token =="
for path in \
  sys/health \
  sys/seal-status \
  sys/audit \
  auth/token/accessors \
  auth/token/revoke-accessor \
  auth/token/lookup-accessor \
  sys/leases/revoke-prefix/database/creds/example \
  sys/leases/lookup/auth/token/create; do
  caps="$(vault token capabilities "$path" 2>/dev/null || echo '(unavailable)')"
  printf '  %-52s -> %s\n' "$path" "$caps"
done

echo "== Current token metadata (lookup-self) =="
vault token lookup -format=json 2>/dev/null \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

if [ "$failures" -gt 0 ]; then
  echo "runbooks verification finished with $failures failure(s)."
  exit 1
fi
echo "All runbooks checks passed."
