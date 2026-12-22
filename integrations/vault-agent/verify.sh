#!/usr/bin/env bash
# vault-agent/verify.sh — read-only checks for the vault-agent example.
# Never prints secret values: only status, policies, role configuration, metadata
# and token metadata. Safe to run against a dev server or a real cluster.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

# Where Vault Agent writes its file sink. Override when the agent runs on another host
# or uses a different path: AGENT_TOKEN_FILE=/run/vault-agent/token bash verify.sh
AGENT_TOKEN_FILE="${AGENT_TOKEN_FILE:-/tmp/vault-agent-token}"

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in approle-login app-read-config; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"
    exit 1
  fi
done

echo "== AppRole auth mount and role configuration (no secret ids) =="
if vault auth list -format=json | grep -q '"approle/"'; then
  echo "[OK] approle/ auth mount present"
else
  echo "[FAIL] approle/ auth mount missing"
  exit 1
fi
vault read -format=json auth/approle/role/app 2>/dev/null \
  | grep -E '"(token_policies|token_ttl|token_max_ttl|token_num_uses|secret_id_num_uses|secret_id_ttl|bind_secret_id)"' \
  || echo "[WARN] role app not readable (missing, or the operator token lacks read on auth/approle/role/app)"

echo "== KV v2 mount and metadata only (no values) =="
if vault secrets list -format=json | grep -q '"secret/"'; then
  echo "[OK] secret/ mount present"
else
  echo "[FAIL] secret/ mount missing"
  exit 1
fi
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Agent auto-auth token (read from the file sink, value never printed) =="
if [ -s "$AGENT_TOKEN_FILE" ]; then
  AGENT_TOKEN="$(cat "$AGENT_TOKEN_FILE")"
  echo "[OK] token sink file present: $AGENT_TOKEN_FILE"
  VAULT_TOKEN="$AGENT_TOKEN" vault token lookup -format=json \
    | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|num_uses)"' || true
  echo "== Capability probes for the agent token =="
  for path in secret/data/app/config secret/metadata/app database/creds/app auth/approle/login; do
    printf '  %-28s -> %s\n' "$path" "$(VAULT_TOKEN="$AGENT_TOKEN" vault token capabilities "$path")"
  done
  echo "Expected: read, list, read, deny. A different answer means the policy drifted."
else
  echo "[SKIP] no token sink file at $AGENT_TOKEN_FILE (agent not running in this environment)"
fi

echo "== Current operator token (lookup-self) =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All vault-agent checks completed."
