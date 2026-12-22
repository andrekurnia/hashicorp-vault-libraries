#!/usr/bin/env bash
# auth/userpass/verify.sh — read-only checks for the userpass example.
# Never prints secret values: only status, metadata, TTLs, policies and token metadata.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in userpass-login userpass-admin; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== userpass auth mount =="
if vault auth list -format=json | grep -q '"userpass/"'; then
  echo "[OK] auth/userpass/ mount present"
else
  echo "[FAIL] auth/userpass/ mount missing"; exit 1
fi
vault auth list -detailed | awk 'NR==1 || /^userpass\//'

echo "== Mount tune (TTLs and optional lockout) =="
vault read -format=json sys/auth/userpass/tune \
  | grep -E '"(default_lease_ttl|max_lease_ttl|token_type|user_lockout_threshold|user_lockout_duration)"' || true

echo "== Users (names only) =="
if vault list -format=json auth/userpass/users | grep -q '"alice"'; then
  echo "[OK] user alice exists"
else
  echo "[FAIL] user alice missing"; exit 1
fi

echo "== User metadata (no password material is returned by this endpoint) =="
vault read -format=json auth/userpass/users/alice \
  | grep -E '"(token_policies|token_ttl|token_max_ttl|token_no_default_policy|token_type)"' || true

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in auth/userpass/login/alice auth/userpass/users/alice/password auth/userpass/users/alice; do
  printf '  %-36s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All auth/userpass checks completed."
