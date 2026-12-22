# Metrics scraper policy: read Vault's telemetry endpoint plus health and seal status.
# Hand this policy to a short-lived token used by Prometheus (or any monitoring agent):
#   vault token create -policy=metrics-reader -ttl=1h -max-ttl=24h -display-name=prometheus-scrape
# The token can read latency/count/lease/token metrics and health state, and nothing else.
# It cannot read secrets, list mounts, manage tokens or change configuration.

# Telemetry endpoint: GET /v1/sys/metrics (JSON by default, ?format=prometheus for scraping).
# Vault's telemetry configuration docs state that a token needs capabilities = ["read", "list"]
# on /v1/sys/metrics to scrape it. No sudo is required for this path.
path "sys/metrics" {
  capabilities = ["read", "list"]
}

# Health endpoint: reports active/standby/sealed state (HTTP 200 active, 429 standby, 503 sealed).
# Allowed so the scraper or a smoke test can record node state alongside the metrics. No sudo.
path "sys/health" {
  capabilities = ["read"]
}

# Seal status: initialized/sealed/progress/version of the node. Read-only; no sudo required.
# Useful when a node is sealed and therefore exports no metrics at all.
path "sys/seal-status" {
  capabilities = ["read"]
}
