# app-read-config — read-only workload policy for the `app` AppRole.
#
# Attached to the token Vault Agent receives from auth/approle/login. It can do
# exactly three things: read one KV v2 secret, read that secret's metadata, and list
# key names under app/. There is no write, no delete, no wildcard and no login path,
# so the agent token cannot mint further tokens.
#
# KV v2 stores data and metadata on separate API paths: "secret/data/..." carries the
# values, "secret/metadata/..." carries versions and custom metadata (never values).

# KV v2 data path: read the current version of the application config secret.
path "secret/data/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata path: read version history and metadata for the same secret.
path "secret/metadata/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list secret key names under app/ (names only, no values).
path "secret/metadata/app" {
  capabilities = ["list"]
}

# Dynamic database credentials for the optional db-creds template (database/creds/app).
# Vault creates a short-lived, leased database user on each read; the agent never needs
# write or delete here. Remove this block if you do not use the database template.
path "database/creds/app" {
  capabilities = ["read"]
}
