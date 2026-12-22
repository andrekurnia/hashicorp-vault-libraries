# ---------------------------------------------------------------------------
# app-read-config.hcl — Vault policy: read-only access to one KV v2 secret
# ---------------------------------------------------------------------------
# THIS IS A VAULT POLICY, NOT THE CONSUL ACL POLICY.
# Write it to Vault with:
#   vault policy write app-read-config policies/app-read-config.hcl
# and attach it to short-lived application tokens, for example:
#   vault token create -policy=app-read-config -ttl=15m -display-name=app-config-reader
#
# The Consul ACL policy that lets the Vault *server* use Consul as storage lives
# in config/consul-vault-policy.hcl. The two files are unrelated.
#
# Least privilege:
#   * read on the single KV v2 data path the application needs;
#   * read on the matching metadata path so the application can check the
#     current version and custom metadata (metadata reads never return values);
#   * nothing else: no list, no create/update, no delete, no other mounts.
# ---------------------------------------------------------------------------

# Allow reading the current version of the application configuration secret
# (KV v2 stores values under the data/ segment of the mount).
path "secret/data/app/config" {
  capabilities = ["read"]
}

# Allow reading metadata for that same secret: current version, version count
# and custom metadata. The response contains no secret values.
path "secret/metadata/app/config" {
  capabilities = ["read"]
}
