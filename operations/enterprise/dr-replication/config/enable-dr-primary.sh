#!/usr/bin/env bash
# operations/enterprise/dr-replication/config/enable-dr-primary.sh
# Vault Enterprise DR replication: enable the DR primary role on ONE cluster and
# mint a single response-wrapped secondary activation token.
#
# Run this ONLY against the cluster you intend to become the DR primary, after
# reading ../README.md. It never prints the activation token: the wrapping
# response is written to $WRAP_FILE with mode 600, and you deliver that file to
# the secondary operator out of band, then delete it.
#
# Prerequisites:
#   - Vault Enterprise binary with a license that lists DR Replication
#   - VAULT_ADDR points at the PRIMARY cluster API (port 8200)
#   - VAULT_TOKEN is a root token or a token bound to
#     policies/replication-operator.hcl (sudo on the exact replication paths)
#   - The secondary cluster is already initialized, unsealed, and reachable on
#     its cluster port (8201) from this cluster
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<PRIMARY_API_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_TOKEN> first}"

SECONDARY_ID="${SECONDARY_ID:-us-east}"
TOKEN_TTL="${TOKEN_TTL:-30m}"
WRAP_FILE="${WRAP_FILE:-./dr-secondary-activation.wrap.json}"

if ! command -v vault >/dev/null 2>&1; then
  echo "ERROR: vault CLI not found on PATH." >&2
  exit 1
fi

# Refuse to continue unless the license actually lists DR Replication.
# Feature strings can differ slightly between releases; adjust the pattern if
# your license output uses a different label.
if ! vault read -format=json sys/license/status | grep -q '"DR Replication"'; then
  echo "ERROR: this cluster's license does not list DR Replication." >&2
  exit 1
fi

# Show the current state before changing anything. If this cluster is already
# a primary, the second write below is harmless, but you should know which
# mode you are in before minting a token.
echo "Current DR status (before changes):"
vault read -format=json sys/replication/dr/status \
  | grep -E '"mode"|"state"|"connection_state"' \
  || echo "  (no DR fields - replication is not enabled yet)"

# Step 1: enable DR primary mode. Restricted endpoint: root token or sudo on
# this exact path. Safe to repeat on an already-enabled primary.
vault write -f sys/replication/dr/primary/enable

# Step 2: mint one response-wrapped activation token with an explicit TTL.
# Default TTL is 30m; the wrapping token is single-use and wraps a token that
# grants full access to replicated data, so treat it like a root token.
umask 077
vault write -format=json sys/replication/dr/primary/secondary-token \
  id="$SECONDARY_ID" \
  ttl="$TOKEN_TTL" > "$WRAP_FILE"
chmod 600 "$WRAP_FILE"

echo "DR primary enabled."
echo "Activation token for secondary '$SECONDARY_ID' (ttl=$TOKEN_TTL) was written"
echo "to $WRAP_FILE with mode 600. The token value is intentionally NOT printed."
echo "Next: hand $WRAP_FILE to the secondary operator, who runs"
echo "  enable-dr-secondary.sh"
echo "Then delete $WRAP_FILE. To invalidate an unused activation instead:"
echo "  vault write sys/replication/dr/primary/revoke-secondary id=\"$SECONDARY_ID\""

# Step 3: print non-secret status only.
vault read sys/replication/dr/status | grep -E 'mode|state|known_secondaries' || true
