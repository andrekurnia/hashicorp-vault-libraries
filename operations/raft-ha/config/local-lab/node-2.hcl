# operations/raft-ha/config/local-lab/node-2.hcl — LOCAL LAB ONLY (loopback, TLS disabled).
# Node 2 joins on its own through retry_join: when it starts it contacts node 1's API
# address, is added to the Raft configuration as a sealed peer, and then waits to be
# unsealed with the same unseal keys as node 1.

disable_mlock = true

storage "raft" {
  path    = "/tmp/vault-lab/node-2/data"
  node_id = "node-2"

  retry_join {
    leader_api_addr = "http://127.0.0.1:8200"
  }
}

listener "tcp" {
  address         = "127.0.0.1:8210"
  cluster_address = "127.0.0.1:8211"
  tls_disable     = true
}

api_addr     = "http://127.0.0.1:8210"
cluster_addr = "http://127.0.0.1:8211"
