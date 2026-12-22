# Annotated vault.hcl anatomy — documentation only, not a ready-to-run file.
# Every block below is a real Vault server configuration stanza; values in <ANGLE_BRACKETS>
# are placeholders. A complete, deployable production config lives in
# operations/raft-ha/config/vault.hcl.

# ---------------------------------------------------------------------------
# storage: exactly one durable backend. "raft" is the integrated HA store.
# ---------------------------------------------------------------------------
storage "raft" {
  path    = "/vault/data"
  node_id = "vault-1"
}

# ---------------------------------------------------------------------------
# seal: optional auto-unseal stanza (replaces manual Shamir unseal).
# Cloud KMS example (see operations/auto-unseal/README.md for AWS/Azure/GCP).
# ---------------------------------------------------------------------------
# seal "awskms" {
#   region     = "us-east-1"
#   kms_key_id = "<KMS_KEY_ID>"
# }

# ---------------------------------------------------------------------------
# listener: client API (:8200) and, for HA nodes, cluster traffic (:8201).
# TLS is mandatory on any non-loopback listener.
# ---------------------------------------------------------------------------
listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/etc/vault/tls/vault.crt"
  tls_key_file    = "/etc/vault/tls/vault.key"
  tls_min_version = "tls12"
}

# ---------------------------------------------------------------------------
# Advertised addresses. Clients and plugins use api_addr; peers use cluster_addr.
# ---------------------------------------------------------------------------
api_addr     = "https://<VAULT_HOST>:8200"
cluster_addr = "https://<VAULT_HOST>:8201"

# mlock keeps Vault memory out of swap. Set to true only where the process cannot
# lock memory (for example some container runtimes without IPC_LOCK).
disable_mlock = false

# Built-in web UI.
ui = true

# Metrics for Prometheus / statsd (see integrations/monitoring/README.md).
telemetry {
  prometheus_retention_time = "30s"
  disable_hostname          = true
}
