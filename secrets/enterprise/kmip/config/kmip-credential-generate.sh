#!/usr/bin/env bash
# config/kmip-credential-generate.sh — generate a KMIP client certificate for a
# Vault Enterprise KMIP scope role and store the response in a 0600 JSON file.
#
# The private key is returned ONLY at generation time. This script never prints
# the private key, the client certificate, or the CA chain to the terminal; it
# prints the serial number and the output path only.
#
# Usage: export VAULT_ADDR and VAULT_TOKEN first, then:
#   bash kmip-credential-generate.sh payments app ./kmip-app-credential.json
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_TOKEN> first}"
SCOPE="${1:-payments}"
ROLE="${2:-app}"
OUT="${3:-kmip-${SCOPE}-${ROLE}-credential.json}"

# Create the file with owner-only permissions before anything is written.
umask 077
vault write -format=json "kmip/scope/${SCOPE}/role/${ROLE}/credential/generate" > "$OUT"
chmod 600 "$OUT"

# Print only non-secret metadata.
if command -v jq >/dev/null 2>&1; then
  echo "credential written to ${OUT} (mode 600); serial: $(jq -r '.data.serial_number' "$OUT")"
else
  echo "credential written to ${OUT} (mode 600); read .data.serial_number and cache the returned serial number"
fi
