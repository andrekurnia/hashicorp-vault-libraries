# config/vault-replication.hcl
# Vault Enterprise performance replication: shared server configuration snippet.
#
# Each cluster (primary and every performance secondary) needs:
#   1. api_addr     - API address (8200) clients and peers use
#   2. cluster_addr - mTLS replication/forwarding address (8201)
#   3. listener cluster_address - bind address of the cluster port
#
# Give every node a unique node_id and every cluster its own storage directory
# and cluster address. Never share storage between clusters.

ui = true

storage "raft" {
  path    = "/vault/data"
  node_id = "perf-primary-node-1"
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/etc/vault.d/tls/vault.crt"
  tls_key_file    = "/etc/vault.d/tls/vault.key"
  tls_min_version = "tls12"
}

# Address clients and secondaries use to reach this node's API.
api_addr = "https://vault-perf-primary.example.com:8200"

# Address peers use for replication and request forwarding.
cluster_addr = "https://vault-perf-primary.example.com:8201"

# Optional tuning stanza for Vault Enterprise replication. Defaults shown.
replication {
  resolver_discover_servers                 = true
  logshipper_buffer_length                  = 16384
  logshipper_buffer_size                    = "5gb"
  best_effort_wal_wait_duration             = "2s"
  replication_canary_write_interval_seconds = 1
}
