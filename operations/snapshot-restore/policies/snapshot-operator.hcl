# Snapshot operator policy: take Raft snapshots and restore them into a fresh cluster.
# Intended for the backup automation (short-lived token, 30m TTL) and for the operator
# performing a restore drill. It grants no secret data access and no cluster-topology changes.
# None of these endpoints is root-protected, so no sudo is granted.

# Stream a snapshot of the active node to a local file (`vault operator raft snapshot save`).
path "sys/storage/raft/snapshot" {
  capabilities = ["read"]
}

# Restore a snapshot on a freshly initialized, isolated cluster
# (`vault operator raft snapshot restore -force`). The -force form bypasses the check
# that the target's seal keys match the snapshot, which is exactly the documented
# restore procedure for a brand-new target cluster.
path "sys/storage/raft/snapshot-force" {
  capabilities = ["update"]
}

# Read cluster membership (`vault operator raft list-peers`) to confirm which node is
# active and reachable before saving or restoring.
path "sys/storage/raft/configuration" {
  capabilities = ["read"]
}
