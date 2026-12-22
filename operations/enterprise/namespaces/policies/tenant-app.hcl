# policies/tenant-app.hcl
# Vault Enterprise tenant application policy (namespace-relative).
#
# Write this policy INSIDE the tenant namespace, for example:
#   VAULT_NAMESPACE=tenant-a vault policy write tenant-app tenant-app.hcl
#
# Intended for the AppRole used by tenant applications. It grants read-only
# access to KV v2 data under secret/app/ inside this namespace and nothing else.
# Paths are relative to the namespace, so the same policy text is safe to reuse
# in every tenant namespace without cross-tenant access.

# Read secret values under the app/ prefix of this namespace's KV v2 mount.
path "secret/data/app/*" {
  capabilities = ["read"]
}

# Read version metadata and list keys under the app/ prefix (KV v2 metadata).
path "secret/metadata/app/*" {
  capabilities = ["read", "list"]
}

# Allow the application token to inspect its own metadata (also in default).
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Allow the application token to renew itself before its 1h TTL expires.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
