# app-secrets — read-only policy for the Kubernetes auth role `app` (Secrets Store CSI).
#
# The hashicorp/vault-csi-provider authenticates as the pod's service account through the
# Kubernetes auth role `app` (see config/secretproviderclass.yaml, parameter roleName) and
# then fetches exactly the objects listed in the SecretProviderClass:
#   - object "app-config" from KV v2     -> secret/data/app/config
#   - optional object "db-creds"         -> database/creds/app
#   - optional object "web-cert" (PUT)   -> pki_int/issue/web-role
# Nothing else is granted: no write on KV, no delete, no /sys, no token endpoints, no
# wildcard. A pod cannot use this policy to read secrets that are not mounted for it,
# because the provider only asks for the secretPath values written in the class.
#
# KV v2 keeps values and metadata on separate API paths: "secret/data/..." returns the
# values, "secret/metadata/..." returns versions and custom metadata (never values).

# KV v2 data path: read the current version of the application config secret
# (SecretProviderClass object "app-config", secretPath "secret/data/app/config").
path "secret/data/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata path: read version history and metadata for the same secret. The CSI
# provider reads metadata when an object pins a version ("?version=N") or needs the
# current version number for the mounted files.
path "secret/metadata/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list secret key names under app/ (names only, never values).
path "secret/metadata/app" {
  capabilities = ["list"]
}

# Dynamic database credentials: every fetch creates a leased database user. The provider
# renders the whole response (username and password) into the mounted file "db-creds".
# Remove this block if the SecretProviderClass does not request database credentials.
path "database/creds/app" {
  capabilities = ["read"]
}

# PKI issuance: sign a leaf certificate with the role "web-role" on mount pki_int. The
# provider calls this endpoint with method PUT (see the "web-cert" object). Issuing is a
# write on the issue endpoint; the role can issue but cannot read or change CA material.
# Remove this block if the SecretProviderClass does not request a certificate.
path "pki_int/issue/web-role" {
  capabilities = ["create", "update"]
}
