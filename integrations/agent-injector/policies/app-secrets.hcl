# app-secrets — read-only policy for pods that authenticate with the Kubernetes role `app`.
#
# The Vault Agent Injector logs the pod's service account in to Vault with Kubernetes auth
# (role `app`) and hands the resulting token to the injected agent. That token carries
# this policy: it can read one KV v2 config secret and request dynamic database
# credentials. No write, no delete, no wildcard, no token-creation or login paths.
#
# KV v2 keeps values and metadata on separate API paths: "secret/data/..." returns the
# values, "secret/metadata/..." returns versions and custom metadata (never values).

# KV v2 data path: read the current version of the application config secret.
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

# Dynamic database credentials: every read creates a new leased database user that
# Vault expires at the end of its TTL. Remove this block if the pod does not use the
# database secrets engine.
path "database/creds/app" {
  capabilities = ["read"]
}
