# policies/replication-readonly.hcl
# Vault Enterprise read-only DR replication monitoring policy.
#
# Safe to bind to monitoring agents and dashboards. It grants no sudo and can
# never change replication topology. None of these endpoints return secrets,
# tokens, or key material.

# Read DR replication status (mode, state, connection_state, WAL counters).
path "sys/replication/dr/status" {
  capabilities = ["read"]
}

# Read combined DR + performance replication status.
path "sys/replication/status" {
  capabilities = ["read"]
}

# Read cluster seal and health information.
path "sys/health" {
  capabilities = ["read"]
}

# Read license details to confirm DR Replication is a licensed feature.
path "sys/license/status" {
  capabilities = ["read"]
}
