#!/usr/bin/env bash
# hardening/config/check-posture.sh — read-only hardening posture checklist.
# Prints [OK] / [FAIL] lines and a reminder of host-side controls that cannot
# be checked over the API. Never prints secret values: only status flags,
# device paths, mount/auth names, policy names and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to check."
  exit 0
fi

failures=0
ok() { echo "[OK] $*"; }
fail() { echo "[FAIL] $*"; failures=$((failures + 1)); }

echo "== 1. Transport: VAULT_ADDR scheme =="
case "${VAULT_ADDR}" in
  https://*)
    ok "VAULT_ADDR uses https"
    ;;
  http://127.0.0.1*|http://localhost*|http://\[::1\]*)
    fail "VAULT_ADDR is plain http on loopback (acceptable only for a local dev server, never for a real cluster)"
    ;;
  http://*)
    fail "VAULT_ADDR is plain http on a non-loopback address — serve the TLS listener instead"
    ;;
  *)
    echo "  (info: unrecognised VAULT_ADDR scheme: ${VAULT_ADDR})"
    ;;
esac

echo "== 2. Initialization and seal state =="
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

seal_json="$(vault read -format=json sys/seal-status 2>/dev/null || true)"
if printf '%s' "$seal_json" | grep -q '"sealed": *false'; then
  ok "sys/seal-status reports sealed=false"
  printf '%s\n' "$seal_json" | grep -E '"(type|n|t|progress|nonce)"' | sed 's/^/  /' || true
else
  fail "sys/seal-status did not report sealed=false"
fi

echo "== 3. Audit devices =="
if audit_json="$(vault audit list -format=json 2>/dev/null)"; then
  devices="$(printf '%s' "$audit_json" | grep -oE '"[^"]*/"[[:space:]]*:' | wc -l | tr -d ' ' || true)"
  if [ "$devices" -ge 2 ]; then
    ok "audit devices enabled: ${devices} (two or more, as recommended)"
  elif [ "$devices" -eq 1 ]; then
    fail "only 1 audit device enabled — add a second device of another type so one failed sink cannot block requests"
  else
    fail "no audit devices enabled — enable at least two (for example file/ and syslog/)"
  fi
  printf '%s' "$audit_json" | grep -oE '"[^"]*/"' | tr -d '"' | sort -u | sed 's/^/  device path: /' || true
else
  fail "cannot list audit devices (token needs read + sudo on sys/audit, or Vault is sealed)"
fi

echo "== 4. Auth methods =="
if auth_json="$(vault auth list -format=json 2>/dev/null)"; then
  ok "auth method list is readable"
  if printf '%s' "$auth_json" | grep -q '"userpass/"'; then
    fail "userpass auth method is enabled — prefer OIDC or short-lived tokens over static passwords for human access"
  else
    ok "userpass auth method is not enabled"
  fi
  printf '%s' "$auth_json" | grep -oE '"[^"]*/"' | tr -d '"' | sort -u | sed 's/^/  auth path: /' || true
else
  fail "cannot list auth methods (token needs read on sys/auth)"
fi

echo "== 5. Secrets engines and lease TTLs (review the TTL columns) =="
if mounts_out="$(vault secrets list -detailed 2>/dev/null)"; then
  ok "secrets engine list is readable"
  printf '%s\n' "$mounts_out" | head -25 | sed 's/^/  /' || true
  echo "  (info: every mount should show numeric Default TTL and Max TTL values, not 'system')"
else
  fail "cannot list secrets engines (token needs read on sys/mounts)"
fi

echo "== 6. Policies: wildcard capabilities =="
if policy_list="$(vault policy list 2>/dev/null)"; then
  ok "policy list is readable"
  wildcard_hits=0
  for p in $policy_list; do
    body="$(vault policy read "$p" 2>/dev/null || true)"
    if printf '%s\n' "$body" | grep -qE 'capabilities[[:space:]]*=[[:space:]]*\[[^]]*"\*"'; then
      fail "policy ${p} grants a wildcard capability (\"*\")"
      wildcard_hits=$((wildcard_hits + 1))
    fi
  done
  if [ "$wildcard_hits" -eq 0 ]; then
    ok "no policy grants a wildcard capability on the policies that were readable"
  fi
  echo "  (info: review every sudo block in your policies and keep a comment explaining why it is required)"
else
  echo "  (info: current token cannot list/read policies; re-run with an operator or root token for this check)"
fi

echo "== 7. Current token hygiene =="
token_json="$(vault token lookup -format=json 2>/dev/null || true)"
if printf '%s' "$token_json" | grep -q '"policies"'; then
  if printf '%s' "$token_json" | grep -q '"root"'; then
    fail "current token carries the root policy — use a scoped, short-lived token for daily work"
  else
    ok "current token is not a root token"
  fi
  printf '%s\n' "$token_json" | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' | sed 's/^/  /' || true
else
  echo "  (info: token lookup-self unavailable)"
fi

echo "== 8. Host-side controls (verify on the node; not visible over the API) =="
cat <<'NOTE'
  - disable_mlock = false in /etc/vault/vault.hcl and swap disabled (swapon --show prints nothing)
  - listener has tls_cert_file / tls_key_file, tls_min_version = "tls12" or "tls13", max_request_size set
  - raw_storage_endpoint unset (default false)
  - /vault/data owned by the vault user, mode 0700; /etc/vault/vault.hcl mode 0640 root:vault
  - /opt/vault/plugins owned root:vault 0750; only intended plugins registered
  - systemd unit: User=vault, ProtectSystem=strict, ReadWritePaths=/vault/data,
    NoNewPrivileges=true, CapabilityBoundingSet=CAP_IPC_LOCK, LimitMEMLOCK=infinity
  - snapshot restore drill completed and backups copied off-host
  - telemetry scraped with a token (unauthenticated_metrics_access = false)
NOTE

if [ "$failures" -gt 0 ]; then
  echo "posture check finished with $failures finding(s)."
  exit 1
fi
echo "All API-visible posture checks passed."
