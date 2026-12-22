# operations/snapshot-restore/config/local-lab/source.hcl — LOCAL LAB ONLY.
# Single-node Raft "source cluster" on loopback with TLS disabled and data in /tmp.
# Local development only: never use this configuration for anything real.

# Local lab only: mlock is disabled so the process can run without CAP_IPC_LOCK.
disable_mlock = true

storage "raft" {
  path    = "/tmp/vault-snap-lab/source/data"
  node_id = "source-1"
}

listener "tcp" {
  address         = "127.0.0.1:8200"
  cluster_address = "127.0.0.1:8201"
  tls_disable     = true
}

api_addr     = "http://127.0.0.1:8200"
cluster_addr = "http://127.0.0.1:8201"
