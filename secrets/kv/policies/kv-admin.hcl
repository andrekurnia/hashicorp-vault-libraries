# KV v2 lifecycle administrator policy for keys under secret/app/.
# Intended for an operator or break-glass persona, not for applications.
# It can inspect version history, soft delete, undelete and permanently destroy versions,
# and remove a key's metadata, but it does NOT grant read on secret/data/* (no values).
# Use it for incident response (destroy versions that held a leaked value) and hygiene.

# KV v2 metadata directory: list key names under app/.
path "secret/metadata/app" {
  capabilities = ["list"]
}

# KV v2 metadata for every key under app/: read version flags (deleted/destroyed/timestamps)
# and delete the metadata record entirely (removes all versions of that key).
path "secret/metadata/app/*" {
  capabilities = ["read", "delete"]
}

# KV v2 soft delete: mark specific versions as deleted (reversible with undelete).
path "secret/delete/app/*" {
  capabilities = ["update"]
}

# KV v2 undelete: restore versions that were soft deleted.
path "secret/undelete/app/*" {
  capabilities = ["update"]
}

# KV v2 destroy: permanently erase the data of specific versions. Irreversible.
path "secret/destroy/app/*" {
  capabilities = ["update"]
}
