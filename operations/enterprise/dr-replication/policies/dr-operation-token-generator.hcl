# policies/dr-operation-token-generator.hcl
# Vault Enterprise least-privilege policy for DR operation token generation only.
#
# Purpose: bind this to the long-lived batch token that is created on the DR
# primary ahead of an outage and stored where failover operators can reach it.
# It can ONLY start, inspect, cancel, and contribute shares to DR operation
# token generation on a DR secondary. It cannot promote, disable, re-tokenize,
# or change replication in any other way.
#
# Batch tokens cannot be renewed or revoked, so keep this policy as narrow as
# possible and set a TTL that covers your failover window.

# Read DR status to confirm this cluster is a secondary before generating.
path "sys/replication/dr/status" {
  capabilities = ["read"]
}

# Start (POST), inspect (GET), or cancel (DELETE) a generation attempt.
# Restricted endpoint: sudo is required on this exact path.
path "sys/replication/dr/secondary/generate-operation-token/attempt" {
  capabilities = ["create", "read", "update", "delete", "sudo"]
}

# Submit a key share toward the DR operation token. Restricted endpoint: sudo required.
path "sys/replication/dr/secondary/generate-operation-token/update" {
  capabilities = ["update", "sudo"]
}
