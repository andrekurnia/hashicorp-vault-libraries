# operations/raft-ha/config/local-lab/node-3.hcl — LOCAL LAB ONLY (loopback, TLS disabled).
# Node 3 has NO retry_join block on purpose: the walkthrough joins it manually with
#   VAULT_ADDR=http://127.0.0.1:8220 vault operator raft join http://127.0.0.1:8200
# and then unseals it. In a real deployment every node carries retry_join stanzas.

disable_mlock = true

storage "raft" {
  path    = "/tmp/vault-lab/node-3/data"
  node_id = "node-3"
}

listener "tcp" {
  address         = "127.0.0.1:8220"
  cluster_address = "127.0.0.1:8221"
  tls_disable     = true
}

api_addr     = "http://127.0.0.1:8220"
cluster_addr = "http://127.0.0.1:8221"
