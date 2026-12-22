# hardening/config/vault-hardened.hcl
#
# Hardened server configuration baseline for a single Vault OSS node using
# integrated storage (Raft). Copy to /etc/vault/vault.hcl and replace every
# <PLACEHOLDER>. TLS certificate and key are provisioned by your CA; this file
# only references their paths.
#
# Version assumption: Vault OSS 1.15+ (tls_reload_interval requires 1.14+).
# Do not enable any option that is not available in Vault OSS on this server:
# an unknown stanza makes Vault refuse to start, which is the intended fail-safe.

# ---------------------------------------------------------------------------
# Storage: integrated storage (Raft)
# ---------------------------------------------------------------------------
storage "raft" {
  path    = "/vault/data"
  node_id = "<NODE_ID>"

  # Join an existing cluster instead of bootstrapping a new one. On the first
  # node of a new cluster omit retry_join and initialize with
  # `vault operator init`. For a new node, use a node_id that has never been a
  # member of the cluster (removed nodes must have their Raft data wiped).
  # retry_join {
  #   leader_api_addr         = "https://<LEADER_HOSTNAME>:8200"
  #   leader_ca_cert_file     = "/etc/vault/tls/ca.crt"
  #   leader_client_cert_file = "/etc/vault/tls/vault.crt"
  #   leader_client_key_file  = "/etc/vault/tls/vault.key"
  # }
}

# ---------------------------------------------------------------------------
# Listener: TLS only, bounded requests, no unauthenticated metrics
# ---------------------------------------------------------------------------
listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"

  tls_cert_file = "/etc/vault/tls/vault.crt"
  tls_key_file  = "/etc/vault/tls/vault.key"

  # TLS 1.2 is the floor; 1.3 is the ceiling. Never set tls_disable = true on a
  # non-loopback listener.
  tls_min_version = "tls12"
  tls_max_version = "tls13"

  # Re-read certificate and key from disk periodically (allowed range 1s-24h).
  # A SIGHUP (systemctl reload vault) also reloads them immediately.
  tls_reload_interval = "10m"

  # Reject oversized requests. 33554432 bytes = 32 MiB, the Vault default;
  # set it explicitly so a configuration drift is visible in review.
  max_request_size = 33554432

  # Bound slow or stalled clients.
  http_read_timeout  = "30s"
  http_write_timeout = "60s"
  http_idle_timeout  = "5m"

  # Metrics scraped through the listener require a token with read on
  # sys/metrics (a metrics-reader policy), never anonymous access.
  telemetry {
    unauthenticated_metrics_access = false
  }
}

# ---------------------------------------------------------------------------
# Advertised addresses
# ---------------------------------------------------------------------------
api_addr     = "https://<NODE_HOSTNAME>:8200"
cluster_addr = "https://<NODE_HOSTNAME>:8201"

# ---------------------------------------------------------------------------
# Memory locking
# ---------------------------------------------------------------------------
# Keep enabled (false is the default). Requires swap to be disabled on the host
# and the service unit to grant CAP_IPC_LOCK with LimitMEMLOCK=infinity, as in
# config/vault.service. Never flip this to true to silence a startup error.
disable_mlock = false

# ---------------------------------------------------------------------------
# UI, plugins, lease defaults
# ---------------------------------------------------------------------------
# Leave the web UI off unless operators actually use it on this listener.
ui = false

# External plugins live here, owned root:vault 0750. See ../plugins/README.md.
plugin_directory = "/opt/vault/plugins"

# Global lease defaults; every mount should still set explicit TTLs with
# `vault secrets tune -default-lease-ttl=... -max-lease-ttl=... <mount>/`.
default_lease_ttl = "1h"
max_lease_ttl     = "24h"

# ---------------------------------------------------------------------------
# Telemetry (authenticated scrape)
# ---------------------------------------------------------------------------
telemetry {
  prometheus_retention_time = "30s"
  disable_hostname          = true
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log_level  = "info"
log_format = "json"

# ---------------------------------------------------------------------------
# Intentionally NOT set
# ---------------------------------------------------------------------------
# raw_storage_endpoint stays unset (default false): /sys/raw exposes raw
# storage reads and writes and must not be reachable on a production listener.
#
# The seal stanza is environment-specific. Shamir seals are the default when no
# seal stanza is present; cloud KMS auto-unseal is configured per
# ../auto-unseal/README.md and is out of scope for this baseline file.
