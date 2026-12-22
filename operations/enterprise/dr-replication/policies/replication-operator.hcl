# policies/replication-operator.hcl
# Vault Enterprise DR replication operator policy (least privilege, DR-only).
#
# Every sys/replication/* endpoint is a restricted endpoint: Vault requires the
# caller to present the root token or a token holding "sudo" on the EXACT path
# being called. That is why each write block below lists "sudo" explicitly, and
# why the comment directly above each block repeats the reason (the validator
# and human reviewers require an explaining comment above every sudo grant).
#
# Bind this policy only to break-glass replication operators. Application
# tokens should never hold sudo on replication paths. For monitoring use
# policies/replication-readonly.hcl instead.

# Read DR replication status (unauthenticated endpoint, still safe to allow).
path "sys/replication/dr/status" {
  capabilities = ["read"]
}

# Read combined DR + performance replication status.
path "sys/replication/status" {
  capabilities = ["read"]
}

# Enable DR primary mode on this cluster. Restricted endpoint: sudo is required.
path "sys/replication/dr/primary/enable" {
  capabilities = ["update", "sudo"]
}

# Demote the DR primary to a secondary. Restricted endpoint: sudo is required.
path "sys/replication/dr/primary/demote" {
  capabilities = ["update", "sudo"]
}

# Disable DR primary mode entirely. Restricted endpoint: sudo is required.
# Caution: re-enabling later creates a new cluster ID and forces secondaries
# to be re-initialized (and again requires sudo on primary/enable).
path "sys/replication/dr/primary/disable" {
  capabilities = ["update", "sudo"]
}

# Generate a response-wrapped DR secondary activation token (id + ttl).
# Restricted endpoint AND documented as requiring sudo capability.
path "sys/replication/dr/primary/secondary-token" {
  capabilities = ["update", "sudo"]
}

# Revoke a DR secondary's activation so the primary stops accepting it.
# Restricted endpoint: sudo is required.
path "sys/replication/dr/primary/revoke-secondary" {
  capabilities = ["update", "sudo"]
}

# Generate a public key on a secondary so the primary can wrap the activation
# token to it (public-key activation method). Restricted endpoint: sudo required.
path "sys/replication/dr/secondary/generate-public-key" {
  capabilities = ["update", "sudo"]
}

# Enable DR secondary mode on this cluster using the activation token.
# Restricted endpoint: sudo is required. Wipes all existing data on the cluster.
path "sys/replication/dr/secondary/enable" {
  capabilities = ["update", "sudo"]
}

# Promote a DR secondary to primary. The request body must also carry a valid
# dr_operation_token. Restricted endpoint: sudo is required.
path "sys/replication/dr/secondary/promote" {
  capabilities = ["update", "sudo"]
}

# Disable DR secondary mode. The request must carry a valid dr_operation_token.
# Restricted endpoint: sudo is required.
path "sys/replication/dr/secondary/disable" {
  capabilities = ["update", "sudo"]
}

# Point a DR secondary at a new primary (token or update_primary_addrs).
# Restricted endpoint: sudo is required and a dr_operation_token is mandatory.
path "sys/replication/dr/secondary/update-primary" {
  capabilities = ["update", "sudo"]
}

# Start, inspect, or cancel generation of a DR operation token on the secondary.
# POST starts the attempt, GET shows progress, DELETE cancels it. This
# restricted endpoint requires sudo.
path "sys/replication/dr/secondary/generate-operation-token/attempt" {
  capabilities = ["create", "read", "update", "delete", "sudo"]
}

# Submit a recovery key (or unseal key) share toward the DR operation token.
# Restricted endpoint: sudo is required.
path "sys/replication/dr/secondary/generate-operation-token/update" {
  capabilities = ["update", "sudo"]
}

# Delete a DR operation token once the drill or failover is complete.
# Restricted endpoint: sudo is required; the body carries dr_operation_token.
path "sys/replication/dr/secondary/operation-token/delete" {
  capabilities = ["update", "sudo"]
}

# Re-index the DR secondary's replicated data. A dr_operation_token must be
# supplied; this restricted endpoint requires sudo.
path "sys/replication/dr/secondary/reindex" {
  capabilities = ["update", "sudo"]
}

# Force a Merkle tree check on the DR secondary. A dr_operation_token must be
# supplied; this restricted endpoint requires sudo.
path "sys/replication/dr/secondary/merkle-check" {
  capabilities = ["update", "sudo"]
}
