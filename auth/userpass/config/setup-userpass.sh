#!/usr/bin/env bash
# auth/userpass/config/setup-userpass.sh — CLI payload for enabling userpass and creating one user.
# Copy-paste or run it against a Vault you control:
#   export VAULT_ADDR="<VAULT_ADDR>"
#   export VAULT_TOKEN="<ROOT_TOKEN>"
#   export USER_PASSWORD="<USER_PASSWORD>"     # never hard-code the password in a file
#   bash auth/userpass/config/setup-userpass.sh
# The password is read from the USER_PASSWORD environment variable and is never echoed.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_TOKEN> first}"
: "${USER_PASSWORD:?export USER_PASSWORD=<USER_PASSWORD> first}"

# Resolve the policies relative to this script so the script works from any directory.
POLICY_DIR="$(cd "$(dirname "$0")/../policies" && pwd)"

# 1. Enable the auth method at its default mount path, auth/userpass/.
vault auth enable userpass

# 2. Set mount-wide lease bounds: tokens default to 1h and can never outlive 4h.
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h userpass/

# 3. Write the login policy and the operator policy.
vault policy write userpass-login "$POLICY_DIR/userpass-login.hcl"
vault policy write userpass-admin "$POLICY_DIR/userpass-admin.hcl"

# 4. Create the user "alice" with an explicit token TTL and maximum TTL.
vault write auth/userpass/users/alice \
  password="$USER_PASSWORD" \
  token_policies="userpass-login" \
  token_ttl=1h \
  token_max_ttl=4h

# 5. Confirm the user exists (metadata only; Vault never returns the password).
vault list auth/userpass/users
vault read auth/userpass/users/alice
