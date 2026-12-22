# OIDC read-only human policy: read one KV v2 secret and inspect the caller's own token.
# Attached to tokens issued by OIDC role "human-readonly" (token_policies) and to the
# external identity group "vault-readonly" (policies), which matches the IdP group of the
# same name from the groups_claim. Read-only: no write, patch, delete, list or metadata
# mutation on any path, and nothing outside this file's two paths.

# KV v2 data path: read the current version of the application config secret.
path "secret/data/app/config" {
  capabilities = ["read"]
}

# Token self-inspection: read the caller's own token metadata (policies, TTL, display name).
# This is the only auth/ path granted; it cannot list, create or revoke any token.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}
