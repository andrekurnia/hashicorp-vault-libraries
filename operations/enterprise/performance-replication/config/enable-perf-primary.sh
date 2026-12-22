#!/usr/bin/env bash
# operations/enterprise/performance-replication/config/enable-perf-primary.sh
# Vault Enterprise performance replication: enable the performance primary role
# on ONE cluster and mint a single response-wrapped secondary activation token.
#
# Run this ONLY against the cluster you intend to become the performance
# primary, after reading ../README.md. The activation token is never printed:
# the wrapping response is written to $WRAP_FILE with mode 600. Deliver it out
# of band, let the secondary operator run enable-perf-secondary.sh, then delete
# the file.
#
# Prerequisites:
#   - Vault Enterprise binary with a license that lists Performance Replication
#   - VAULT_ADDR points at the PRIMARY cluster API (port 8200)
#   - VAULT_TOKEN is a root token or a token bound to
#     policies/replication-operator.hcl (sudo on the exact replication paths)
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<PRIMARY_API_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_TOKEN> first}"

SECONDARY_ID="${SECONDARY_ID:-us-west}"
TOKEN_TTL="${TOKEN_TTL:-30m}"
WRAP_FILE="${WRAP_FILE:-./perf-secondary-activation.wrap.json}"

if ! command -v vault >/dev/null 2>&1; then
  echo "ERROR: vault CLI not found on PATH." >&2
  exit 1
fi

# Refuse unless the license lists Performance Replication. Feature strings can
# differ slightly between releases; adjust the pattern if yours differs.
if ! vault read -format=json sys/license/status | grep -q '"Performance Replication"'; then
  echo "ERROR: this cluster's license does not list Performance Replication." >&2
  exit 1
fi

echo "Current performance replication status (before changes):"
vault read -format=json sys/replication/performance/status \
  | grep -E '"mode"|"state"|"connection_state"' \
  || echo "  (no performance fields - replication is not enabled yet)"

# Step 1: enable performance primary mode. Restricted endpoint: root or sudo.
vault write -f sys/replication/performance/primary/enable

# Step 2: mint one response-wrapped activation token with an explicit TTL.
# The wrapping token is single-use and wraps a credential that can enable a
# secondary that receives all replicated data.
umask 077
vault write -format=json sys/replication/performance/primary/secondary-token \
  id="$SECONDARY_ID" \
  ttl="$TOKEN_TTL" > "$WRAP_FILE"
chmod 600 "$WRAP_FILE"

echo "Performance primary enabled."
echo "Activation token for secondary '$SECONDARY_ID' (ttl=$TOKEN_TTL) was written"
echo "to $WRAP_FILE with mode 600. The token value is intentionally NOT printed."
echo "Next: hand $WRAP_FILE to the secondary operator, who runs"
echo "  enable-perf-secondary.sh"
echo "Then delete $WRAP_FILE. To invalidate an unused activation instead:"
echo "  vault write sys/replication/performance/primary/revoke-secondary id=\"$SECONDARY_ID\""

# Step 3: print non-secret status only.
vault read sys/replication/performance/status | grep -E 'mode|state|known_secondaries' || true
