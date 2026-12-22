# ---------------------------------------------------------------------------
# app-read-config.hcl — least-privilege Vault policy for an application
# ---------------------------------------------------------------------------
# Written for HCP Vault Dedicated (HashiCorp-managed Vault Enterprise), and it
# works unchanged on any self-managed Vault.
#
# Apply it on the cluster with:
#   vault policy write app-read-config policies/app-read-config.hcl
# (HCP Vault Dedicated: run from the top-level `admin` scope — see README.md.)
# Then attach it to short-lived application tokens instead of handing out the
# HCP admin token:
#   vault token create -policy=app-read-config -ttl=15m -display-name=app-config-reader
#
# Least privilege:
#   * read on one KV v2 data path (the application configuration secret);
#   * read on the matching metadata path (current version and custom metadata;
#     metadata responses contain no secret values);
#   * nothing else: no list, no create/update/patch/delete, no other mounts,
#     no sudo, no wildcards.
# ---------------------------------------------------------------------------

# Allow the application to read the current version of its configuration
# secret. KV v2 stores values under the data/ segment of the mount.
path "secret/data/app/config" {
  capabilities = ["read"]
}

# Allow the application to read metadata for the same secret (current version,
# version count, custom metadata) without exposing any secret value.
path "secret/metadata/app/config" {
  capabilities = ["read"]
}
