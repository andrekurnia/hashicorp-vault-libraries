# ---------------------------------------------------------------------------
# vault-consul.hcl — production-shaped Vault server config with Consul storage
# ---------------------------------------------------------------------------
# Replace every <PLACEHOLDER> with a value from your own environment. This is a
# server configuration file (not a Vault policy): start Vault with
#   vault server -config=/etc/vault.d/vault-consul.hcl
#
# Notes:
#   * `storage "consul"` has NO `tls_disable` and NO `disable_clustering`
#     parameter. Choose plain HTTP or TLS with `scheme`; for TLS also set
#     `tls_ca_file` (and `tls_cert_file` / `tls_key_file` if Consul requires
#     client certificates) and keep `tls_min_version` at "tls12" or higher.
#   * Prefer the CONSUL_HTTP_TOKEN environment variable over the `token` field
#     so the Consul ACL token never sits in this file. If you export
#     CONSUL_HTTP_TOKEN, delete the `token` line below; if you keep the line,
#     make sure the file is readable only by the vault user (mode 0600).
#   * With Consul storage Vault registers itself in Consul as service "vault"
#     automatically and the health check follows the seal status. That is why
#     the separate service_registration stanza is commented out: you only need
#     it when the storage backend is something other than Consul.
# ---------------------------------------------------------------------------

ui = true

# mlock is disabled here so the file also works in containers and lab VMs.
# In production, keep mlock enabled (remove this line) and grant CAP_IPC_LOCK.
disable_mlock = true

# Addresses every Vault node can reach. Required for HA and for the Consul
# service registration / standby request forwarding.
api_addr     = "https://<VAULT_NODE_IP>:8200"
cluster_addr = "https://<VAULT_NODE_IP>:8201"

# ---------------------------------------------------------------------------
# Storage: Consul KV (barrier-encrypted data) + HA lock through Consul sessions
# ---------------------------------------------------------------------------
storage "consul" {
  address = "127.0.0.1:8500"
  path    = "vault/"
  scheme  = "http"

  # Consul ACL token created from config/consul-vault-policy.hcl.
  # Preferred alternative: export CONSUL_HTTP_TOKEN on the Vault server and
  # remove this line.
  token = "<CONSUL_ACL_TOKEN>"

  # Name Vault registers in the Consul catalog. Keep it in sync with the
  # `service "vault"` rule in config/consul-vault-policy.hcl.
  service = "vault"

  # HA lock tuning: how long the Consul session lives and how long a node
  # waits to acquire the lock before becoming a standby.
  session_ttl    = "15s"
  lock_wait_time = "15s"

  # Health check timeout and parallelism for Consul operations.
  check_timeout = "5s"
  max_parallel  = "128"

  # For Consul over TLS, switch scheme to "https" and set the client TLS
  # material. `tls_disable` does not exist in this stanza.
  # scheme          = "https"
  # tls_ca_file     = "<CONSUL_CA_CERT_PATH>"
  # tls_cert_file   = "<CONSUL_CLIENT_CERT_PATH>"
  # tls_key_file    = "<CONSUL_CLIENT_KEY_PATH>"
  # tls_min_version = "tls12"
}

# Optional (Vault 1.4.0+): explicit Consul service registration. Not needed
# with Consul storage because Vault auto-registers; keep it for setups where
# storage is integrated storage but discovery should still go through Consul.
# Note that this stanza takes a full URL including the scheme.
# service_registration "consul" {
#   address = "http://127.0.0.1:8500"
#   token   = "<CONSUL_ACL_TOKEN>"
#   service = "vault"
# }

# ---------------------------------------------------------------------------
# Listener: client-facing API on 8200, cluster traffic on 8201
# ---------------------------------------------------------------------------
listener "tcp" {
  address       = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"

  # TLS is mandatory for any non-loopback listener. tls_disable is a listener
  # parameter (default false) and must stay false here.
  tls_cert_file = "<TLS_CERT_PATH>"
  tls_key_file  = "<TLS_KEY_PATH>"
  tls_min_version = "tls12"

  # Do not turn this on in production: it would let unauthenticated clients
  # read /v1/sys/metrics. Keep scraping authenticated (see ../monitoring/).
  telemetry {
    unauthenticated_metrics_access = false
  }
}

# ---------------------------------------------------------------------------
# Telemetry (optional): metrics for Prometheus / statsd
# ---------------------------------------------------------------------------
telemetry {
  disable_hostname         = true
  prometheus_retention_time = "30s"
}
