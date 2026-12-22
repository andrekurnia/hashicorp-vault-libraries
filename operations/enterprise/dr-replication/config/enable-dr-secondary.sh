#!/usr/bin/env bash
# operations/enterprise/dr-replication/config/enable-dr-secondary.sh
# Vault Enterprise DR replication: enable THIS cluster as a DR secondary of a
# primary cluster, using the activation token written by enable-dr-primary.sh.
#
# DESTRUCTIVE: sys/replication/dr/secondary/enable IMMEDIATELY WIPES all data
# on the target cluster. Never run this against a cluster that holds data you
# need, and never against the primary itself. The script refuses to run if DR
# replication already has a mode configured on this cluster.
#
# Prerequisites:
#   - Vault Enterprise binary with a license that lists DR Replication
#   - VAULT_ADDR points at the SECONDARY cluster API (port 8200)
#   - VAULT_TOKEN is the secondary cluster's root token or a token bound to
#     policies/replication-operator.hcl
#   - $WRAP_FILE holds the wrapped activation token produced on the primary
#   - The secondary can reach the primary API (8200) for unwrapping and the
#     primary cluster port (8201) for mTLS replication
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<SECONDARY_API_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<SECONDARY_ROOT_TOKEN> first}"

PRIMARY_API_ADDR="${PRIMARY_API_ADDR:?export PRIMARY_API_ADDR=<PRIMARY_API_ADDR> first}"
CA_FILE="${CA_FILE:-/etc/vault.d/tls/ca.crt}"
WRAP_FILE="${WRAP_FILE:-./dr-secondary-activation.wrap.json}"

if ! command -v vault >/dev/null 2>&1; then
  echo "ERROR: vault CLI not found on PATH." >&2
  exit 1
fi

if [ ! -f "$WRAP_FILE" ]; then
  echo "ERROR: activation file $WRAP_FILE not found. Copy it from the primary operator." >&2
  exit 1
fi

# Refuse if this cluster already has a DR mode configured. Re-running enable on
# an existing secondary or primary is not a supported way to re-point it.
if vault read -format=json sys/replication/dr/status 2>/dev/null | grep -q '"mode"'; then
  echo "ERROR: DR replication already has a mode on this cluster; refusing to re-enable." >&2
  echo "Use sys/replication/dr/secondary/update-primary (with a DR operation token) instead." >&2
  exit 1
fi

# Extract the wrapping token without printing it. jq is preferred; the sed
# fallback handles the standard single-token wrap_info response.
if command -v jq >/dev/null 2>&1; then
  WRAPPING_TOKEN="$(jq -r '.wrap_info.token' "$WRAP_FILE")"
else
  WRAPPING_TOKEN="$(sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$WRAP_FILE" | head -n 1)"
fi
if [ -z "$WRAPPING_TOKEN" ] || [ "$WRAPPING_TOKEN" = "null" ]; then
  echo "ERROR: could not read a wrapping token from $WRAP_FILE." >&2
  exit 1
fi

echo "About to WIPE all data on this cluster ($VAULT_ADDR) and enable it as a"
echo "DR secondary of $PRIMARY_API_ADDR using the token in $WRAP_FILE."
echo "Type 'yes' to proceed:"
read -r CONFIRM
if [ "$CONFIRM" != "yes" ]; then
  echo "Aborted. Nothing was changed."
  exit 1
fi

# Enable the DR secondary. Restricted endpoint: root or sudo on the exact path.
# The token value is passed as an argument, so it can briefly appear in the
# local process list; on shared hosts prefer the equivalent JSON payload in
# config/dr-secondary-enable.json sent over TLS with curl.
vault write sys/replication/dr/secondary/enable \
  token="$WRAPPING_TOKEN" \
  primary_api_addr="$PRIMARY_API_ADDR" \
  ca_file="$CA_FILE"

unset WRAPPING_TOKEN

echo "DR secondary enabled. Secure-delete $WRAP_FILE now:"
echo "  rm -f \"$WRAP_FILE\""
echo "Status (secondary side):"
vault read sys/replication/dr/status | grep -E 'mode|state|connection_state|last_remote_wal' || true
