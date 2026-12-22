#!/usr/bin/env bash
# config/transform-setup.sh — configure the Vault Enterprise Transform secrets
# engine demo (role, template, transformations, optional ACL policies) on a
# cluster you own. Prints metadata only; never encodes or decodes data here.
# Usage: export VAULT_ADDR / VAULT_TOKEN first, then: bash transform-setup.sh
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_TOKEN> first}"
cd "$(dirname "$0")"

# Enable the Transform engine with explicit lease TTLs. Transform issues no
# leases of its own, but the mount is tuned for consistency with every other
# secrets engine in this library.
if ! vault secrets list -format=json | grep -q '"transform/"'; then
  vault secrets enable -path=transform -default-lease-ttl=1h -max-lease-ttl=24h transform
fi
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h transform/

# Optional: write the ACL policies when the policies/ directory is present.
if [ -f ../policies/transform-admin.hcl ]; then
  vault policy write transform-admin ../policies/transform-admin.hcl
fi
if [ -f ../policies/payments-app.hcl ]; then
  vault policy write payments-app ../policies/payments-app.hcl
fi

# 1. Role: binds encode/decode access to a named set of transformations.
vault write transform/role/payments @role-payments.json

# 2. Custom regex template (FF1 over three digit groups, decode format alias).
vault write transform/template/acct-number @template-acct-number.json

# 3. Transformations. The role must exist before allowed_roles can reference
#    it; builtin templates cannot be created or deleted.
vault write transform/transformations/fpe/ccn-fpe @transform-fpe-ccn.json
vault write transform/transformations/fpe/acct-fpe @transform-fpe-acct.json
vault write transform/transformations/masking/ccn-masking @transform-masking-ccn.json
vault write transform/transformations/tokenization/ccn-tokenization @transform-tokenization-ccn.json

# Show what was configured (metadata only, no data values).
vault read transform/role/payments
vault list transform/transformation
