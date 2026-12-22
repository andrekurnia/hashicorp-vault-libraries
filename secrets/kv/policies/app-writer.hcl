# Service-owner policy: a workload that owns secrets under secret/app/ may read and write
# values, merge partial updates with patch, and list/read metadata (never delete them).
# Every write is expected to carry -cas=<current_version>; the operator can enforce that
# with `vault kv metadata put -cas-required secret/app/<key>`.
# Wildcards: one trailing `/*` per path, nothing broader.

# KV v2 data path for every key under app/: read values, create and update versions, patch.
path "secret/data/app/*" {
  capabilities = ["create", "update", "patch", "read"]
}

# KV v2 metadata path for every key under app/: read version history, no metadata writes.
path "secret/metadata/app/*" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list key names under app/ (names only).
path "secret/metadata/app" {
  capabilities = ["list"]
}
