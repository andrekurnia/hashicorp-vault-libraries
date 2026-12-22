#!/usr/bin/env bash
# operations/enterprise/namespaces/config/tenant-setup.sh
# Vault Enterprise namespaces: provision one tenant namespace end to end.
#
# Creates (all on the cluster addressed by VAULT_ADDR):
#   1. root-namespace policy root-namespace-admin (root namespace)      [if missing]
#   2. namespace <TENANT>/ with owner custom metadata                   [root namespace]
#   3. KV v2 mount secret/ with explicit TTLs                           [tenant namespace]
#   4. policies tenant-admin and tenant-app                             [tenant namespace]
#   5. userpass auth tuned to explicit TTLs + tenant admin user         [tenant namespace]
#   6. approle auth tuned to explicit TTLs + app role (no secret_id)    [tenant namespace]
#   7. rate-limit and lease-count quotas for <TENANT>/                  [root namespace]
#
# Run with a root-namespace operator context:
#   export VAULT_ADDR="<VAULT_ADDR>"
#   export VAULT_TOKEN="<ROOT_NAMESPACE_TOKEN>"
#   export TENANT="tenant-a"
#   export TENANT_OWNER="payments-team"
#   export TENANT_ADMIN_PASSWORD="<TENANT_ADMIN_PASSWORD>"   # or the script prompts
#   bash tenant-setup.sh
#
# The script never prints passwords, tokens, secret IDs, or secret values.
# It never deletes anything; re-running skips resources that already exist.

set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_NAMESPACE_TOKEN> first}"

if [ -n "${VAULT_NAMESPACE:-}" ]; then
  echo "ERROR: unset VAULT_NAMESPACE; this script must run in the root namespace." >&2
  exit 1
fi

if ! command -v vault >/dev/null 2>&1; then
  echo "ERROR: vault CLI not found on PATH." >&2
  exit 1
fi

TENANT="${TENANT:-tenant-a}"
TENANT="${TENANT%/}"
TENANT_OWNER="${TENANT_OWNER:-<TENANT_OWNER>}"
TENANT_ADMIN_USERNAME="${TENANT_ADMIN_USERNAME:-tenant-admin}"

# Explicit TTLs used throughout this example (override via environment).
MOUNT_DEFAULT_TTL="${MOUNT_DEFAULT_TTL:-1h}"
MOUNT_MAX_TTL="${MOUNT_MAX_TTL:-24h}"
AUTH_DEFAULT_TTL="${AUTH_DEFAULT_TTL:-1h}"
ADMIN_TOKEN_TTL="${ADMIN_TOKEN_TTL:-1h}"
ADMIN_TOKEN_MAX_TTL="${ADMIN_TOKEN_MAX_TTL:-8h}"
APP_TOKEN_TTL="${APP_TOKEN_TTL:-1h}"
APP_TOKEN_MAX_TTL="${APP_TOKEN_MAX_TTL:-4h}"
SECRET_ID_TTL="${SECRET_ID_TTL:-30m}"

case "$TENANT" in
  ""|root|sys|audit|auth|cubbyhole|identity)
    echo "ERROR: '$TENANT' is not a valid namespace name (reserved or empty)." >&2
    exit 1
    ;;
esac
if printf '%s' "$TENANT" | grep -q '[[:space:]]'; then
  echo "ERROR: namespace names cannot contain spaces." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POLICY_DIR="$SCRIPT_DIR/../policies"

in_tenant() {
  VAULT_NAMESPACE="$TENANT" vault "$@"
}

# Refuse unless the license lists Namespaces.
if ! vault read -format=json sys/license/status | grep -q '"Namespaces"'; then
  echo "ERROR: this cluster's license does not list Namespaces." >&2
  exit 1
fi

# Collect the tenant admin password without echoing it.
if [ -z "${TENANT_ADMIN_PASSWORD:-}" ]; then
  read -r -s -p "Password for tenant admin user '$TENANT_ADMIN_USERNAME' (not echoed): " TENANT_ADMIN_PASSWORD
  echo
  if [ -z "$TENANT_ADMIN_PASSWORD" ]; then
    echo "ERROR: a password is required (or export TENANT_ADMIN_PASSWORD)." >&2
    exit 1
  fi
fi

echo "== 1. Root-namespace operator policy =="
if vault policy list | grep -qx 'root-namespace-admin'; then
  echo "   root-namespace-admin already exists (left unchanged)"
else
  vault policy write root-namespace-admin "$POLICY_DIR/root-namespace-admin.hcl"
  echo "   wrote root-namespace-admin in the root namespace"
fi

echo "== 2. Tenant namespace =="
if vault namespace lookup "${TENANT}/" >/dev/null 2>&1; then
  echo "   namespace ${TENANT}/ already exists (left unchanged)"
else
  vault namespace create -custom-metadata="owner=${TENANT_OWNER}" "${TENANT}/"
  echo "   created namespace ${TENANT}/"
fi

echo "== 3. KV v2 mount inside ${TENANT}/ (default_lease_ttl=${MOUNT_DEFAULT_TTL}, max_lease_ttl=${MOUNT_MAX_TTL}) =="
if in_tenant secrets list -format=json | grep -q '"secret/"'; then
  echo "   secret/ already mounted in ${TENANT}/ (left unchanged)"
else
  in_tenant secrets enable -path=secret -version=2 \
    -default-lease-ttl="$MOUNT_DEFAULT_TTL" \
    -max-lease-ttl="$MOUNT_MAX_TTL" kv
  echo "   mounted KV v2 at ${TENANT}/secret/"
fi

echo "== 4. Namespace-relative policies inside ${TENANT}/ =="
in_tenant policy write tenant-admin "$POLICY_DIR/tenant-admin.hcl"
in_tenant policy write tenant-app "$POLICY_DIR/tenant-app.hcl"
echo "   wrote tenant-admin and tenant-app inside ${TENANT}/"

echo "== 5. userpass auth for tenant admins (token_ttl=${ADMIN_TOKEN_TTL}, token_max_ttl=${ADMIN_TOKEN_MAX_TTL}) =="
if in_tenant auth list -format=json | grep -q '"userpass/"'; then
  echo "   userpass already enabled in ${TENANT}/ (tuning TTLs)"
else
  in_tenant auth enable -path=userpass userpass
  echo "   enabled userpass at ${TENANT}/auth/userpass/"
fi
in_tenant auth tune -default-lease-ttl="$AUTH_DEFAULT_TTL" -max-lease-ttl="$ADMIN_TOKEN_MAX_TTL" userpass/
in_tenant write auth/userpass/users/"$TENANT_ADMIN_USERNAME" \
  password="$TENANT_ADMIN_PASSWORD" \
  token_policies="tenant-admin" \
  token_ttl="$ADMIN_TOKEN_TTL" \
  token_max_ttl="$ADMIN_TOKEN_MAX_TTL"
unset TENANT_ADMIN_PASSWORD
echo "   tenant admin user '$TENANT_ADMIN_USERNAME' configured (password not printed)"

echo "== 6. approle auth for tenant apps (token_ttl=${APP_TOKEN_TTL}, token_max_ttl=${APP_TOKEN_MAX_TTL}) =="
if in_tenant auth list -format=json | grep -q '"approle/"'; then
  echo "   approle already enabled in ${TENANT}/ (tuning TTLs)"
else
  in_tenant auth enable -path=approle approle
  echo "   enabled approle at ${TENANT}/auth/approle/"
fi
in_tenant auth tune -default-lease-ttl="$AUTH_DEFAULT_TTL" -max-lease-ttl="$APP_TOKEN_MAX_TTL" approle/
in_tenant write auth/approle/role/app \
  token_policies="tenant-app" \
  token_ttl="$APP_TOKEN_TTL" \
  token_max_ttl="$APP_TOKEN_MAX_TTL" \
  secret_id_num_uses=5 \
  secret_id_ttl="$SECRET_ID_TTL" \
  token_num_uses=1
echo "   approle role 'app' configured (no secret_id generated here)"

echo "== 7. Per-tenant quotas for path ${TENANT}/ (created from the root namespace) =="
vault write "sys/quotas/rate-limit/${TENANT}-rate" \
  path="${TENANT}/" rate=100 interval="1s" block_interval="5s"
vault write "sys/quotas/lease-count/${TENANT}-leases" \
  path="${TENANT}/" max_leases=1000
echo "   created ${TENANT}-rate (100 req/1s, block 5s) and ${TENANT}-leases (max 1000)"

echo
echo "Tenant ${TENANT}/ provisioned. Next steps (run by the tenant or operator):"
echo "  - Tenant admin login:"
echo "      VAULT_NAMESPACE=${TENANT} vault login -method=userpass username=\"${TENANT_ADMIN_USERNAME}\""
echo "  - Application AppRole secret_id (run inside the namespace, do not print):"
echo "      VAULT_NAMESPACE=${TENANT} vault write -f -format=json auth/approle/role/app/secret-id > app-secret-id.json"
echo "  - Verification from this topic folder: bash ../verify.sh"
