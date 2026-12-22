#!/usr/bin/env bash
# config/install-policies.sh — install the Vault Enterprise Sentinel EGP and
# RGP policies from this directory on a cluster you own.
# Read-only afterwards: lists and reads back metadata only.
# Usage: export VAULT_ADDR / VAULT_TOKEN first, then: bash install-policies.sh
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_TOKEN> first}"
cd "$(dirname "$0")"

# EGP: block delete / destroy on production KV v2 paths (hard-mandatory).
vault write sys/policies/egp/deny-prod-delete \
  policy=@deny-prod-delete.sentinel \
  paths="secret/data/prod/*,secret/metadata/prod/*,secret/delete/prod/*,secret/undelete/prod/*,secret/destroy/prod/*" \
  enforcement_level=hard-mandatory

# RGP: cap token TTLs for tokens that carry this policy (hard-mandatory).
vault write sys/policies/rgp/restrict-token-ttl \
  policy=@restrict-token-ttl.sentinel \
  enforcement_level=hard-mandatory

# RGP: allowlist the policies a governed token may request for child tokens
# (soft-mandatory, so an audited override is possible).
vault write sys/policies/rgp/restrict-token-policies \
  policy=@restrict-token-policies.sentinel \
  enforcement_level=soft-mandatory

# Show what is installed (names and metadata only, no secrets involved).
echo "== EGP policies =="
vault list sys/policies/egp
echo "== RGP policies =="
vault list sys/policies/rgp
