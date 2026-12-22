# policies/replication-operator.hcl
# Vault Enterprise performance replication operator policy (least privilege).
#
# Every sys/replication/* endpoint is a restricted endpoint: the caller must be
# the root token or hold "sudo" on the exact path being called. Each write
# block below therefore lists "sudo" and the comment directly above it states
# why (the validator and human reviewers require that comment above a sudo
# grant). Bind this policy only to replication operators, never to apps or to
# general monitoring. Monitoring should use policies/replication-readonly.hcl.

# Read performance replication status (mode, state, WAL counters, peers).
path "sys/replication/performance/status" {
  capabilities = ["read"]
}

# Read combined DR + performance replication status.
path "sys/replication/status" {
  capabilities = ["read"]
}

# Enable performance primary mode. Restricted endpoint: sudo is required.
path "sys/replication/performance/primary/enable" {
  capabilities = ["update", "sudo"]
}

# Demote the performance primary. Restricted endpoint: sudo is required.
path "sys/replication/performance/primary/demote" {
  capabilities = ["update", "sudo"]
}

# Disable performance primary mode. Restricted endpoint: sudo is required.
# Re-enabling later changes the cluster ID (and again requires sudo).
path "sys/replication/performance/primary/disable" {
  capabilities = ["update", "sudo"]
}

# Mint a response-wrapped performance secondary activation token (id + ttl).
# Restricted endpoint documented as requiring sudo capability.
path "sys/replication/performance/primary/secondary-token" {
  capabilities = ["update", "sudo"]
}

# Revoke a performance secondary registration so the primary stops accepting it.
# Restricted endpoint: sudo is required.
path "sys/replication/performance/primary/revoke-secondary" {
  capabilities = ["update", "sudo"]
}

# Create, read, or delete a path filter for a specific secondary cluster ID.
# The wildcard matches the secondary cluster ID (read secondary_id from
# status). Every method on this restricted endpoint requires sudo.
path "sys/replication/performance/primary/paths-filter/*" {
  capabilities = ["create", "read", "update", "delete", "sudo"]
}

# Read the dynamically generated path filter on the primary.
# Restricted endpoint: sudo is required.
path "sys/replication/performance/primary/dynamic-filter/*" {
  capabilities = ["read", "sudo"]
}

# Read the dynamically generated path filter on the secondary.
# Restricted endpoint: sudo is required.
path "sys/replication/performance/secondary/dynamic-filter/*" {
  capabilities = ["read", "sudo"]
}

# Generate the secondary public key so activation can avoid an API call back
# to the primary. Restricted endpoint: sudo is required.
path "sys/replication/performance/secondary/generate-public-key" {
  capabilities = ["update", "sudo"]
}

# Enable performance secondary mode with an activation token. Restricted
# endpoint: sudo is required. Wipes all existing data on the cluster.
path "sys/replication/performance/secondary/enable" {
  capabilities = ["update", "sudo"]
}

# Promote a performance secondary to primary. Demote the original primary
# first; clients re-authenticate after. Restricted endpoint: sudo is required.
path "sys/replication/performance/secondary/promote" {
  capabilities = ["update", "sudo"]
}

# Disable performance secondary mode. Restricted endpoint: sudo is required.
path "sys/replication/performance/secondary/disable" {
  capabilities = ["update", "sudo"]
}

# Point a performance secondary at a new primary using either a new activation
# token or update_primary_addrs. Restricted endpoint: sudo is required.
path "sys/replication/performance/secondary/update-primary" {
  capabilities = ["update", "sudo"]
}
