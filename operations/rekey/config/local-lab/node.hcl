# Local single-node lab server for the rekey / root-token walkthrough.
# In-memory-style throwaway setup for a workstation ONLY: plain HTTP on loopback, data under
# /tmp. Never copy this file to a real host — see ../../../raft-ha/config/vault.hcl for a
# production template with TLS and mlock enabled.

storage "raft" {
  path    = "/tmp/vault-rekey-lab/data"
  node_id = "rekey-lab-1"
}

listener "tcp" {
  address     = "127.0.0.1:8200"
  tls_disable = true
}

api_addr     = "http://127.0.0.1:8200"
cluster_addr = "http://127.0.0.1:8201"

# Lab only: the server runs as your own user against /tmp, so memory locking is skipped.
disable_mlock = true

# The CLI defaults its token helper to ~/.vault-token; the lab writes tokens to /tmp files
# instead, so no persistent token helper interaction is needed.
ui = true
