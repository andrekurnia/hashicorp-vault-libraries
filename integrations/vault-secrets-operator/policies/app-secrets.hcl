# app-secrets — read-only policy for the Kubernetes auth role `app`.
#
# The Vault Secrets Operator (VSO) authenticates with the Kubernetes role `app` (see
# config/vaultauth.yaml) and syncs or issues the paths below. Every synced object uses
# the same narrow policy: one KV v2 config secret, one dynamic database role and one PKI
# issuance role. No write, no delete, no wildcard, no /sys or token endpoints.
#
# KV v2 keeps values and metadata on separate API paths: "secret/data/..." returns the
# values, "secret/metadata/..." returns versions and custom metadata (never values).

# KV v2 data path: read the current version of the application config secret
# (VaultStaticSecret mount "secret", path "app/config").
path "secret/data/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata path: read version history and metadata for the same secret.
path "secret/metadata/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list secret key names under app/ (names only).
path "secret/metadata/app" {
  capabilities = ["list"]
}

# Dynamic database credentials: every read creates a leased database user
# (VaultDynamicSecret mount "database", path "creds/app"). Remove if unused.
path "database/creds/app" {
  capabilities = ["read"]
}

# PKI issuance: sign a certificate with the role "web-role" on mount pki_int
# (VaultPKISecret). Issuing is a write on the issue endpoint; nothing else on pki_int
# is granted, so the operator can issue but cannot read or change CA material.
path "pki_int/issue/web-role" {
  capabilities = ["create", "update"]
}
