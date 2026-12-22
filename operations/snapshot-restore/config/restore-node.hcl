# operations/snapshot-restore/config/restore-node.hcl — isolated restore target (one node).
# Use this on the temporary host that receives a snapshot during a restore or DR drill.
# Rules for the target:
#   - brand-new, EMPTY data directory (freshly initialized with temporary keys, then overwritten)
#   - NO retry_join to the production cluster and no cluster_addr pointing at production
#   - no network path from production clients, load balancers, monitoring or automation
#   - same or newer Vault version than the cluster that produced the snapshot
#   - matching external plugin binaries copied into plugin_directory before the restore
# Destroy the host (and its data directory) after the drill is verified.

storage "raft" {
  path    = "/vault-restore/data"
  node_id = "restore-1"
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/etc/vault/tls/vault.crt"
  tls_key_file    = "/etc/vault/tls/vault.key"
  tls_min_version = "tls12"

  # Snapshot uploads can take longer than the 30s default. Raise only if the restore
  # request times out on a large archive.
  # http_read_timeout = "180s"
}

api_addr     = "https://restore-1.restore.internal:8200"
cluster_addr = "https://restore-1.restore.internal:8201"

disable_mlock = false
ui            = true
log_level     = "info"
log_format    = "standard"
