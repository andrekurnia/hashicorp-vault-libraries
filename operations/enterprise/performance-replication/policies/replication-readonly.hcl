# policies/replication-readonly.hcl
# Vault Enterprise read-only performance replication monitoring policy.
#
# Safe for dashboards and monitoring agents: no sudo, no write endpoints, and
# none of these paths return secrets, tokens, or key material.

# Read performance replication status (mode, state, WAL counters, peers).
path "sys/replication/performance/status" {
  capabilities = ["read"]
}

# Read combined DR + performance replication status.
path "sys/replication/status" {
  capabilities = ["read"]
}

# Read seal and health status.
path "sys/health" {
  capabilities = ["read"]
}

# Read license details to confirm Performance Replication is licensed.
path "sys/license/status" {
  capabilities = ["read"]
}
