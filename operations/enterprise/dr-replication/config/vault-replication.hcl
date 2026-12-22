# config/vault-replication.hcl
# Vault Enterprise DR replication: shared server configuration snippet.
#
# Both the primary and the DR secondary need three things for replication:
#   1. api_addr   - the address secondaries and clients use for the API (8200)
#   2. cluster_addr - the address peers use for mTLS cluster traffic (8201)
#   3. listener cluster_address - bind address of the cluster port
#
# Change node_id, paths, and hostnames for the secondary copy. Keep
# storage paths and cluster addresses unique per cluster.

ui = true

storage "raft" {
  path    = "/vault/data"
  node_id = "primary-node-1"
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/etc/vault.d/tls/vault.crt"
  tls_key_file    = "/etc/vault.d/tls/vault.key"
  tls_min_version = "tls12"
}

# Address clients and secondaries use to reach this node's API.
api_addr = "https://vault-primary.example.com:8200"

# Address other Vault nodes use for replication and request forwarding.
cluster_addr = "https://vault-primary.example.com:8201"

# Optional tuning stanza for Vault Enterprise replication. All fields below
# are documented replication tuning parameters; defaults are shown.
replication {
  resolver_discover_servers                 = true
  logshipper_buffer_length                  = 16384
  logshipper_buffer_size                    = "5gb"
  best_effort_wal_wait_duration             = "2s"
  replication_canary_write_interval_seconds = 1
}
