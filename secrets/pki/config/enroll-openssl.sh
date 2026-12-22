#!/usr/bin/env bash
# secrets/pki/config/enroll-openssl.sh — CSR enrollment against the intermediate PKI mount.
#
# The workload generates its own key pair locally (the private key never leaves this host)
# and asks Vault to SIGN a CSR using the "web" role on pki_int/. Because the key is created
# here, the response contains only the certificate and chain, no private key.
#
# Prerequisites: VAULT_ADDR, VAULT_TOKEN (token allowed to call pki_int/sign/web),
# openssl, curl, jq. Run from secrets/pki after the walkthrough in examples/basic/README.md:
#
#   export VAULT_ADDR="<VAULT_ADDR>"
#   export VAULT_TOKEN="<TOKEN>"
#   bash config/enroll-openssl.sh app.example.com
#
# Everything is written under a temporary directory that is deleted on exit.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<TOKEN> first}"
for tool in openssl curl jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "missing required tool: $tool" >&2; exit 1; }
done

CN="${1:-app.example.com}"
MOUNT="pki_int"
ROLE="web"
TTL="24h"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Generate an EC P-256 private key and a CSR with CN=<hostname> (no SANs in this minimal CSR).
openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/leaf.key"
openssl req -new -key "$WORK/leaf.key" -subj "/CN=${CN}" -out "$WORK/leaf.csr"

# 2. Build the sign request body: PEM CSR as a JSON string, plus CN and an explicit TTL.
jq -n --rawfile csr "$WORK/leaf.csr" --arg cn "$CN" --arg ttl "$TTL" \
  '{csr: $csr, common_name: $cn, ttl: $ttl, format: "pem"}' > "$WORK/request.json"

# 3. POST to the sign endpoint. The token goes in a header; the response contains the
#    certificate, issuing CA, ca_chain and serial_number (never the private key).
curl -sS -H "X-Vault-Token: ${VAULT_TOKEN}" -X POST \
  -d @"$WORK/request.json" \
  "${VAULT_ADDR}/v1/${MOUNT}/sign/${ROLE}" > "$WORK/response.json"

if jq -e '.errors' "$WORK/response.json" >/dev/null 2>&1; then
  echo "Vault returned errors:" >&2
  jq -r '.errors[]' "$WORK/response.json" >&2
  exit 1
fi

# 4. Extract the certificate, the intermediate chain and the serial number.
jq -r '.data.certificate' "$WORK/response.json" > "$WORK/leaf.crt"
jq -r '.data.issuing_ca' "$WORK/response.json" > "$WORK/issuing_ca.crt"
jq -r '.data.ca_chain[]?' "$WORK/response.json" > "$WORK/ca_chain.pem"
SERIAL="$(jq -r '.data.serial_number' "$WORK/response.json")"

# 5. Show the public certificate facts only (subject, issuer, validity, serial).
echo "Issued certificate for ${CN} (serial ${SERIAL})"
openssl x509 -in "$WORK/leaf.crt" -noout -subject -issuer -dates -serial

# 6. Verify the leaf against the intermediate chain. -partial_chain lets the intermediate
#    itself act as the trust anchor for this local check; in production the root CA is the anchor.
openssl verify -partial_chain -CAfile "$WORK/ca_chain.pem" "$WORK/leaf.crt"
echo "The temporary directory (including leaf.key) is deleted on exit; in a real run the key stays on the service host."
echo "To revoke this certificate later: vault write ${MOUNT}/revoke serial_number=\"${SERIAL}\""
