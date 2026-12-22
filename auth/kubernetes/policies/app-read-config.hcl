# Application policy: read one KV v2 secret and list secret key names under app/.
# The Kubernetes auth role "app" attaches this policy to tokens issued to the
# app's service account, so the pod gets read-only access to its own config.
# Mount path is `secret` (KV v2). No write, delete or metadata mutation is allowed.

# KV v2 data path: read the current version of the app config secret.
path "secret/data/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata path for the same secret: version history and custom metadata, never values.
path "secret/metadata/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list secret key names under app/ (names only).
path "secret/metadata/app" {
  capabilities = ["list"]
}
