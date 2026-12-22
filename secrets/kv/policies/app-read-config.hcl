# Application policy: read ONE KV v2 secret and list key names under app/.
# Mount path: secret/ (KV v2). No write, patch, delete or metadata mutation is allowed.
# KV v2 splits one logical secret across several API paths:
#   secret/data/<key>      -> values (read/create/update/patch)
#   secret/metadata/<key>  -> version history and custom metadata, never values
#   secret/delete|undelete|destroy/<key> -> version lifecycle
# A reader only ever needs the data path for one exact key plus a metadata list path.

# KV v2 data path: read the current version of the app config secret.
path "secret/data/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list secret key names under app/ (names only, no values).
path "secret/metadata/app" {
  capabilities = ["list"]
}
