# operations/raft-ha/config/local-lab/node-1.hcl — LOCAL LAB ONLY.
# Three Vault processes on 127.0.0.1, TLS disabled, data in /tmp: this is for learning
# the Raft join/failover flow on a laptop and is never a production configuration.
# Node 1 bootstraps the cluster: it has NO retry_join block and is the only node initialized.

# Local lab only: mlock is disabled so the process can run without CAP_IPC_LOCK.
disable_mlock = true

storage "raft" {
  path    = "/tmp/vault-lab/node-1/data"
  node_id = "node-1"
}

listener "tcp" {
  address         = "127.0.0.1:8200"
  cluster_address = "127.0.0.1:8201"
  tls_disable     = true
}

api_addr     = "http://127.0.0.1:8200"
cluster_addr = "http://127.0.0.1:8201"
