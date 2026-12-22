# ---------------------------------------------------------------------------
# vault-consul-dev.hcl — loopback-only lab config: Vault server + Consul storage
# ---------------------------------------------------------------------------
# Used by examples/basic/README.md against a local `consul agent -dev`.
# Everything here listens on 127.0.0.1 and the Consul dev agent runs with ACLs
# disabled, so this file must NOT be used outside a local development machine.
# It is a server configuration file, not a Vault policy.
# ---------------------------------------------------------------------------

ui = true

# In-memory dev hosts usually cannot lock memory; required for the lab.
disable_mlock = true

# Single loopback node: these addresses are also what standby nodes would use
# to forward requests in a real cluster.
api_addr     = "http://127.0.0.1:8200"
cluster_addr = "http://127.0.0.1:8201"

# Consul storage backend pointed at the local dev agent (plain HTTP, no ACL).
# No `token` line: the lab Consul agent runs without ACLs. In production use
# config/vault-consul.hcl with an ACL token and TLS instead.
storage "consul" {
  address = "127.0.0.1:8500"
  path    = "vault/"
  scheme  = "http"

  # Vault registers itself as service "vault" in the Consul catalog with a
  # health check that follows the seal status.
  service = "vault"

  session_ttl    = "15s"
  lock_wait_time = "15s"
  check_timeout  = "5s"
}

# Plain HTTP listener for loopback only. For anything else use TLS:
# tls_cert_file / tls_key_file and leave tls_disable at its default false.
listener "tcp" {
  address     = "127.0.0.1:8200"
  tls_disable = true
}

telemetry {
  disable_hostname          = true
  prometheus_retention_time = "30s"
}
