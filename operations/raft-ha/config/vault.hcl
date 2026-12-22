# operations/raft-ha/config/vault.hcl — production reference configuration for ONE node
# of a 3- or 5-node Vault OSS cluster on integrated storage (Raft).
# Copy this file to /etc/vault.d/vault.hcl on every node and replace every <PLACEHOLDER>.
# TLS is mandatory: the listener certificate must cover <NODE_HOSTNAME> in its SANs.

# ---------------------------------------------------------------------------
# storage: integrated Raft. One data directory per node on persistent local disk.
# node_id is unique per node for the lifetime of the cluster and must never be reused.
# ---------------------------------------------------------------------------
storage "raft" {
  path    = "/vault/data"
  node_id = "<NODE_ID>"

  # retry_join lists the other nodes' API addresses so a node that restarts or is
  # freshly installed finds the leader on its own and joins as a sealed peer.
  # The first node of the cluster starts without these blocks; every other node
  # points at two peers. The leader's certificate must be verifiable with the CA
  # below, and the joining node presents its own listener certificate as client cert.
  retry_join {
    leader_api_addr         = "https://<PEER_1_HOSTNAME>:8200"
    leader_ca_cert_file     = "/etc/vault/tls/ca.crt"
    leader_client_cert_file = "/etc/vault/tls/vault.crt"
    leader_client_key_file  = "/etc/vault/tls/vault.key"
  }
  retry_join {
    leader_api_addr         = "https://<PEER_2_HOSTNAME>:8200"
    leader_ca_cert_file     = "/etc/vault/tls/ca.crt"
    leader_client_cert_file = "/etc/vault/tls/vault.crt"
    leader_client_key_file  = "/etc/vault/tls/vault.key"
  }
}

# ---------------------------------------------------------------------------
# listener: :8200 serves the API and UI, :8201 is the Raft cluster port.
# TLS is enforced; tls_min_version = "tls12" refuses older protocol versions.
# ---------------------------------------------------------------------------
listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/etc/vault/tls/vault.crt"
  tls_key_file    = "/etc/vault/tls/vault.key"
  tls_min_version = "tls12"

  # Uncomment only if large snapshot downloads or restores time out on a slow link.
  # The server closes idle client connections after http_idle_timeout (default 5m).
  # http_read_timeout  = "60s"
  # http_write_timeout = "60s"
}

# ---------------------------------------------------------------------------
# Advertised addresses. api_addr is what clients, standbys and plugins use to
# reach THIS node; cluster_addr is what Raft peers use. Both must match the
# certificate SANs and must not be 127.0.0.1 in a real cluster.
# ---------------------------------------------------------------------------
api_addr     = "https://<NODE_HOSTNAME>:8200"
cluster_addr = "https://<NODE_HOSTNAME>:8201"

# Keep memory locked (mlock) so secrets are never written to swap.
# The systemd unit grants CAP_IPC_LOCK; set true only if the platform cannot lock memory.
disable_mlock = false

# Built-in web UI.
ui = true

# Metrics for Prometheus scraping. Bind it to an internal interface.
# See operations/telemetry/README.md for scrape configuration and alerts.
telemetry {
  prometheus_retention_time = "30s"
  disable_hostname          = true
}

# ---------------------------------------------------------------------------
# Optional: cloud KMS auto-unseal. When present, all nodes must use the same
# KMS key and `vault operator init` is run with -recovery-shares/-recovery-threshold.
# See operations/auto-unseal/README.md for the AWS, Azure and GCP stanzas.
# ---------------------------------------------------------------------------
# seal "awskms" {
#   region     = "us-east-1"
#   kms_key_id = "<KMS_KEY_ID>"
# }

# ---------------------------------------------------------------------------
# Operational logging. Vault logs to stdout/stderr, collected by systemd-journald.
# ---------------------------------------------------------------------------
log_level  = "info"
log_format = "standard"
