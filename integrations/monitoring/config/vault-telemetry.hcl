# vault-telemetry.hcl — telemetry settings to merge into a Vault server config.
#
# This file is a reference snippet, not a complete server configuration: merge
# the `telemetry` stanza and the `telemetry { ... }` sub-block of the listener
# into your existing Vault server config file, then reload or restart Vault.
#
# Verified parameter names (Vault server configuration docs):
#   telemetry.prometheus_retention_time  duration Prometheus keeps samples in
#                                        memory ("24h" default, "0" disables).
#   telemetry.disable_hostname           omit the hostname label from metrics.
#   listener.tcp.telemetry.unauthenticated_metrics_access
#                                        allow GET /v1/sys/metrics without a
#                                        token; defaults to false.

# Server-wide telemetry settings.
telemetry {
  # Keep the last 30 seconds of samples in memory so a Prometheus server that
  # scrapes every 15-30 seconds always finds fresh data. Short values bound
  # memory use; increase only if Prometheus scrapes less often.
  prometheus_retention_time = "30s"

  # Do not add a hostname label to every metric. Useful when nodes are
  # replaced or renamed; identify the cluster with a Prometheus target label
  # instead (see prometheus.yml).
  disable_hostname = true
}

# The listener that serves the Vault API and the /v1/sys/metrics endpoint.
# Merge this sub-block into your real listener "tcp" stanza; the addresses and
# TLS file paths below are placeholders.
listener "tcp" {
  address       = "127.0.0.1:8200"
  tls_cert_file = "<TLS_CERT_PATH>"
  tls_key_file  = "<TLS_KEY_PATH>"

  telemetry {
    # Keep metrics authenticated: Prometheus must present the scrape token
    # minted from the metrics-scraper policy. Only set this to true in an
    # isolated lab where the metrics port is unreachable by untrusted clients.
    unauthenticated_metrics_access = false
  }
}
