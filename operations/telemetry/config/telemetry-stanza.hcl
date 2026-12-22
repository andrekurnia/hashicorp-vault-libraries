# vault.hcl — telemetry snippets for a Vault OSS server
#
# Two independent blocks matter for monitoring:
#   1. the top-level `telemetry { ... }` stanza    -> push targets + Prometheus retention
#   2. the `telemetry { ... }` block inside the     -> per-listener behaviour (unauthenticated
#      `listener "tcp"` block                          access to /v1/sys/metrics on that listener)
#
# All values below are parameters verified against the official Vault
# "telemetry" configuration docs. Copy the blocks you need into your vault.hcl;
# do not paste this file as-is (it is not a complete server configuration).

# ---------------------------------------------------------------------------
# 1. Top-level telemetry stanza: where metrics go and how long they live in memory
# ---------------------------------------------------------------------------
telemetry {
  # Prometheus pull model. Vault keeps a rolling window of metric samples in memory and
  # returns them from GET /v1/sys/metrics?format=prometheus. Default is "24h"; "0" disables
  # Prometheus telemetry entirely. Keep this comfortably longer than the scrape interval
  # (e.g. 2-3x): with a 30s scrape, 60s-120s is plenty and bounds memory growth.
  prometheus_retention_time = "60s"

  # Recommended by the docs: do not prefix metric names (and gauges) with the hostname.
  # Without this, every node exports differently named series such as
  # vault_<hostname>_core_unsealed, which breaks shared dashboards and alert rules.
  disable_hostname = true

  # Optional: attach the hostname as a `host` label instead of a name prefix. Because it is a
  # label (not part of the name), series from all nodes stay comparable.
  enable_hostname_label = true

  # Optional push targets (use one or more; leave unset if you only scrape with Prometheus):
  # -- Statsite, UDP or TCP depending on the address scheme:
  # statsite_address = "statsite.internal:8125"
  # -- StatsD (UDP):
  # statsd_address = "statsd.internal:8125"
  # -- DogStatsD (UDP) with global tags:
  # dogstatsd_addr = "dogstatsd.internal:8125"
  # dogstatsd_tags = ["env:prod", "service:vault"]

  # How often high-cardinality usage gauges (token counts, entity counts, secret counts) are
  # refreshed. Default "10m"; "none" disables collection. This is why vault.token.count can
  # look up to one period stale.
  # usage_gauge_period = "10m"

  # Optional: keep only selected metric prefixes (prefix_filter entries are "+name" to allow
  # or "-name" to drop, with filter_default controlling unlisted metrics).
  # filter_default = true
  # prefix_filter = ["+vault.core", "+vault.expire", "+vault.token", "-vault.route"]
}

# ---------------------------------------------------------------------------
# 2. Listener-level telemetry: authenticated scraping by default
# ---------------------------------------------------------------------------
# Production shape: TLS listener, /v1/sys/metrics stays authenticated (a bearer token with the
# metrics-reader policy is required). This is the recommended default.
listener "tcp" {
  address       = "<PRIVATE_IP>:8200"
  cluster_address = "<PRIVATE_IP>:8201"
  tls_cert_file = "/etc/vault.d/tls/vault.crt"
  tls_key_file  = "/etc/vault.d/tls/vault.key"
  tls_min_version = "tls12"

  telemetry {
    # Default false. Keep it false when Prometheus sends a bearer token: only the active node
    # answers /v1/sys/metrics and the scrape token is checked by Vault's policy engine.
    unauthenticated_metrics_access = false
  }
}

# ---------------------------------------------------------------------------
# 3. OPTIONAL: unauthenticated metrics on every node (standby included)
# ---------------------------------------------------------------------------
# Uncomment ONLY on a listener that is reachable exclusively from your monitoring network.
# With unauthenticated_metrics_access = true, any client that can reach the listener can read
# /v1/sys/metrics without a token, and standby nodes answer with their OWN metrics instead of
# redirecting to the active node. Handy when you want per-node series (seal state, raft
# latency, in-flight requests) from every node without distributing scrape tokens.
#
# listener "tcp" {
#   address         = "<PRIVATE_IP>:8200"
#   cluster_address = "<PRIVATE_IP>:8201"
#   tls_cert_file   = "/etc/vault.d/tls/vault.crt"
#   tls_key_file    = "/etc/vault.d/tls/vault.key"
#   tls_min_version = "tls12"
#
#   telemetry {
#     unauthenticated_metrics_access = true
#   }
# }
