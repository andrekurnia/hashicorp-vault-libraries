# LDAP read-only human policy: read one KV v2 secret and inspect the caller's own token.
# Attached to tokens issued by ldap logins whose directory group "vault-readonly" is mapped
# in Vault (vault write auth/ldap/groups/vault-readonly policies="ldap-readonly-app").
# Read-only: no write, patch, delete, list or metadata mutation on any path, and nothing
# outside this file's two paths.

# KV v2 data path: read the current version of the team application config secret.
path "secret/data/team/app/config" {
  capabilities = ["read"]
}

# Token self-inspection: read the caller's own token metadata (policies, TTL, display name).
# This is the only auth/ path granted; it cannot list, create or revoke any token.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}
