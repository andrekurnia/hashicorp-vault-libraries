# Raft operator policy: inspect cluster membership, tune autopilot, remove dead peers
# and trigger a clean failover. Intended for a short-lived operator token created with
# `-ttl=30m -max-ttl=2h` (see examples/basic/README.md), never for applications.
# None of these paths returns secret data; all of them change cluster topology or state.

# Read cluster membership: `vault operator raft list-peers` (server_id, address, voter flag).
path "sys/storage/raft/configuration" {
  capabilities = ["read"]
}

# Read and update the autopilot configuration (`vault operator raft autopilot get-config`
# and `set-config`): stabilization time, dead-server cleanup and quorum guard rails.
path "sys/storage/raft/autopilot/configuration" {
  capabilities = ["read", "update"]
}

# Read autopilot state (`vault operator raft autopilot state`): health, voters, failure tolerance.
path "sys/storage/raft/autopilot/state" {
  capabilities = ["read"]
}

# Remove a dead or decommissioned peer by server_id (`vault operator raft remove-peer`).
path "sys/storage/raft/remove-peer" {
  capabilities = ["update"]
}

# Force the active node to hand leadership to a standby (`vault operator step-down`).
# Used only for planned maintenance or failover drills.
# Vault requires sudo on this root-protected endpoint in addition to update.
path "sys/step-down" {
  capabilities = ["update", "sudo"]
}
