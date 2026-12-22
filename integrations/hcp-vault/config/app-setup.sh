#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# app-setup.sh — prepare KV v2, a placeholder secret, a least-privilege policy
# and a short-lived application token on an HCP Vault Dedicated cluster
# ---------------------------------------------------------------------------
# The commands are ordinary Vault CLI/API calls; the same script also works
# against any self-managed Vault 1.x server with a token that may manage
# mounts and policies.
#
# Requires:
#   VAULT_ADDR   cluster endpoint copied from the HCP portal, for example
#                https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200
#   VAULT_TOKEN  admin token generated in the HCP portal (valid 6 hours) or
#                another token allowed to manage mounts and policies
#   Top-level admin scope selected for the CLI: HCP Vault Dedicated serves the
#   API from its `admin` top-level scope. Set the VAULT_NAMESPACE environment
#   variable to the value admin in your shell before running this script
#   (see ../../README.md, section "Scopes and the admin token").
#
# What this script creates:
#   * KV v2 secrets engine at secret/ with default_lease_ttl 1h, max 24h
#   * placeholder secret secret/app/config
#   * Vault policy app-read-config (read-only on that path and its metadata)
#   * a short-lived application token (ttl 15m) carrying that policy
#
# Placeholders only: <DB_USERNAME>, <DB_PASSWORD>. `vault token create` prints
# the new application token once; store it in your password manager and never
# commit it.
# ---------------------------------------------------------------------------
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR first, e.g. https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200}"
: "${VAULT_TOKEN:?export VAULT_TOKEN first (generate an admin token in the HCP portal)}"

if ! command -v vault >/dev/null 2>&1; then
  echo "ERROR: vault CLI not found on PATH" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POLICY_FILE="${SCRIPT_DIR}/../policies/app-read-config.hcl"

# 1. Enable KV v2 at secret/ and record explicit lease TTLs on the mount.
#    If `vault secrets list` already shows a secret/ KV v2 mount (some cluster
#    templates pre-create one), skip the enable line and keep the tune line.
vault secrets enable -path=secret -version=2 kv
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/

# 2. Write a placeholder secret. Replace both values with real ones from your
#    secret manager; never commit them.
vault kv put secret/app/config username="<DB_USERNAME>" password="<DB_PASSWORD>"

# 3. Upload the least-privilege application policy.
vault policy write app-read-config "${POLICY_FILE}"

# 4. Mint a short-lived application token (explicit TTL: 15 minutes).
vault token create -policy=app-read-config -ttl=15m -display-name=app-config-reader

echo
echo "Done. Use the application token printed above for reads only; keep the"
echo "admin token for initial configuration and emergencies. Run verify.sh next."
