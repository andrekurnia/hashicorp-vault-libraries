# operations/snapshot-restore/config/local-lab/target.hcl — LOCAL LAB ONLY.
# Fresh, isolated single-node Raft "restore target" on loopback, TLS disabled, data in /tmp.
# It has no retry_join and listens on different ports (8300/8301) so it cannot be confused
# with the source. Local development only: never use this configuration for anything real.

# Local lab only: mlock is disabled so the process can run without CAP_IPC_LOCK.
disable_mlock = true

storage "raft" {
  path    = "/tmp/vault-snap-lab/target/data"
  node_id = "target-1"
}

listener "tcp" {
  address         = "127.0.0.1:8300"
  cluster_address = "127.0.0.1:8301"
  tls_disable     = true
}

api_addr     = "http://127.0.0.1:8300"
cluster_addr = "http://127.0.0.1:8301"
