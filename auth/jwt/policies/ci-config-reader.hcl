# CI policy: read the CI configuration secret and list keys under ci/ (KV v2).
# JWT role "ci-deploy" attaches this policy to tokens issued to CI jobs whose
# JWT carries the right issuer, audience and bound claims. Read-only: no write,
# delete or metadata mutation. Mount path is `secret` (KV v2).

# KV v2 data path: read the current version of the CI config secret.
path "secret/data/ci/config" {
  capabilities = ["read"]
}

# KV v2 metadata path for the same secret: version history and custom metadata, never values.
path "secret/metadata/ci/config" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list secret key names under ci/ (names only).
path "secret/metadata/ci" {
  capabilities = ["list"]
}
