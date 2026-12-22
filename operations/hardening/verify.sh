#!/usr/bin/env bash
# hardening/verify.sh — read-only checks for the hardening example.
# Never prints secret values: only status flags, device paths, mount/auth names,
# policy names, TTL metadata and token metadata.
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
  fail "Vault is sealed"
fi
printf '%s\n' "$status_json" | grep -E '"(version|ha_enabled|cluster_name)"' || true

echo "== Transport (VAULT_ADDR scheme) =="
case "${VAULT_ADDR}" in
  https://*)
    ok "VAULT_ADDR uses https"
    ;;
  http://127.0.0.1*|http://localhost*|http://\[::1\]*)
    echo "  (info: VAULT_ADDR is plain http on loopback — expected only for a local dev server)"
    ;;
  http://*)
    fail "VAULT_ADDR is plain http on a non-loopback address"
    ;;
  *)
    echo "  (info: unrecognised VAULT_ADDR scheme)"
    ;;
esac

echo "== Seal status (vault read sys/seal-status) =="
seal_json="$(vault read -format=json sys/seal-status 2>/dev/null || true)"
if printf '%s' "$seal_json" | grep -q '"initialized": *true'; then
  ok "sys/seal-status reports initialized=true"
else
  fail "sys/seal-status unreachable or not initialized"
fi
printf '%s\n' "$seal_json" | grep -E '"(sealed|progress|n|t|version|type)"' || true

echo "== Audit devices (vault audit list; body server-side control) =="
if audit_json="$(vault audit list -format=json 2>/dev/null)"; then
  devices="$(printf '%s' "$audit_json" | grep -oE '"[^"]*/"[[:space:]]*:' | wc -l | tr -d ' ' || true)"
  if [ "$devices" -ge 2 ]; then
    ok "audit devices enabled: ${devices}"
  elif [ "$devices" -eq 1 ]; then
    echo "  (info: 1 audit device enabled — the hardening baseline recommends two or more; see config/check-posture.sh)"
  else
    echo "  (info: no audit devices enabled — expected on a dev server; see config/check-posture.sh)"
  fi
  printf '%s' "$audit_json" | grep -oE '"[^"]*/"' | tr -d '"' | sort -u | sed 's/^/  device path: /' || true
else
  echo "  (info: token cannot list audit devices; needs read + sudo on sys/audit)"
fi

echo "== Auth methods (vault auth list) =="
if auth_out="$(vault auth list 2>/dev/null)"; then
  ok "auth method list is readable"
  printf '%s\n' "$auth_out" | awk 'NR==1 || $1 ~ /\// {print "  " $1}' | head -15 || true
else
  fail "cannot list auth methods (token needs read on sys/auth)"
fi

echo "== Secrets engines and lease TTLs (vault secrets list -detailed) =="
if mounts_out="$(vault secrets list -detailed 2>/dev/null)"; then
  ok "secrets engine list is readable"
  printf '%s\n' "$mounts_out" | grep -E '^(Path|[[:space:]]*[a-z0-9-]+/)' | head -20 || true
  echo "  (info: review the Default TTL and Max TTL columns — numeric values on every mount, not 'system')"
else
  fail "cannot list secrets engines (token needs read on sys/mounts)"
fi

echo "== Policy hardening-auditor =="
if policy_list="$(vault policy list 2>/dev/null)"; then
  if printf '%s\n' "$policy_list" | grep -qx "hardening-auditor"; then
    ok "policy hardening-auditor exists"
  else
    fail "policy hardening-auditor missing (run: vault policy write hardening-auditor ../../policies/hardening-auditor.hcl)"
  fi
else
  echo "  (info: current token cannot list policies; run with an operator/root token to check the policy)"
fi

echo "== Current token metadata (lookup-self) =="
token_json="$(vault token lookup -format=json 2>/dev/null || true)"
if printf '%s' "$token_json" | grep -q '"policies"'; then
  if printf '%s' "$token_json" | grep -q '"root"'; then
    echo "  (info: current token has the root policy — fine for verification; use a scoped token for daily work)"
  else
    ok "current token is not a root token"
  fi
  printf '%s\n' "$token_json" | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true
else
  echo "  (info: token lookup-self unavailable)"
fi

echo "== Capability probes for the current token =="
for path in sys/health sys/seal-status sys/audit sys/mounts sys/auth; do
  caps="$(vault token capabilities "$path" 2>/dev/null || echo '(unavailable)')"
  printf '  %-18s -> %s\n' "$path" "$caps"
done

echo "== Host-side controls not visible over the API =="
echo "  (info: verify on the node — swap disabled, disable_mlock = false, listener TLS settings,"
echo "   raw_storage_endpoint unset, file permissions, systemd sandboxing, snapshot restore drill)"

if [ "$failures" -gt 0 ]; then
  echo "hardening verification finished with $failures failure(s)."
  exit 1
fi
echo "All hardening checks completed."
