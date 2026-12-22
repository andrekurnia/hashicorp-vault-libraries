# ---------------------------------------------------------------------------
# consul-vault-policy.hcl — Consul ACL policy for Vault's Consul storage token
# ---------------------------------------------------------------------------
# THIS IS A CONSUL ACL POLICY, NOT A VAULT POLICY.
# It is uploaded to Consul with `consul acl policy create`, not to Vault with
# `vault policy write`. It grants the Vault *server* the minimum access it
# needs to store its barrier-encrypted data in Consul and to hold the HA lock.
#
# Syntax: Consul 1.4+ HCL2-style ACL rules (key_prefix / service / agent_prefix
# / session_prefix blocks). Consul 0.8-1.3 used the older key / service / agent
# / session block names.
#
# Create the policy and a token bound to it:
#   consul acl policy create -name vault-storage \
#     -rules @config/consul-vault-policy.hcl
#   consul acl token create -policy-name vault-storage \
#     -description "Vault storage backend"
# The token output contains a SecretID. Export it as CONSUL_HTTP_TOKEN in the
# Vault server's environment (preferred) or place it in the `token` field of
# the `storage "consul"` stanza. Never commit the value.
# ---------------------------------------------------------------------------

# Vault stores all of its data below the "vault/" key prefix configured with
# `path = "vault/"` in the storage stanza. Write access here is required: Vault
# creates, updates and deletes keys as it persists barrier ciphertext and
# lock/session metadata. Narrow this prefix to match `path` exactly.
key_prefix "vault/" {
  policy = "write"
}

# Vault registers itself in the Consul catalog as service "vault" (override the
# name with `service = "..."` in the storage stanza — keep the two in sync).
# Write access lets Vault create and update its own service entry and health
# check. Vault does not need to write any other service.
service "vault" {
  policy = "write"
}

# Vault reads a small amount of local agent information (for example during
# startup and health checks). Read-only access to agent data is sufficient.
agent_prefix "" {
  policy = "read"
}

# Vault coordinates its active/standby lock through Consul sessions: it creates
# a session, renews it and deletes it on shutdown. Session write access is
# required for the lock to work. Vault does not need to read or write other
# Consul data through sessions.
session_prefix "" {
  policy = "write"
}
