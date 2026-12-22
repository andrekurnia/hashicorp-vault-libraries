# metrics-scraper.hcl — least-privilege Vault policy for the Prometheus scrape token.
#
# Purpose:
#   The Prometheus server uses a dedicated Vault token bound to this policy to
#   read Vault's telemetry through the /v1/sys/metrics endpoint, and to renew
#   itself so operators never need long-lived static tokens.
#
# What these capabilities allow (and do not allow):
#   * Read telemetry counters and gauges (aggregated numbers only; Vault
#     telemetry never carries secret values).
#   * Read cluster health for liveness and readiness checks.
#   * Renew the scraper's own token before its short TTL expires.
#   Nothing here grants access to secrets, mounts, policies, audit devices or
#   other tokens.
#
# Usage:
#   vault policy write metrics-scraper policies/metrics-scraper.hcl
#   vault token create -policy=metrics-scraper -ttl=24h -display-name=prometheus-scraper
#
#   For a token that renews itself indefinitely, create it as a periodic token
#   (vault token create -policy=metrics-scraper -period=24h ...). Creating a
#   periodic token requires the sudo capability on auth/token/create, which the
#   operator's token has and this policy intentionally does not.

# Allow the Prometheus server to scrape Vault telemetry metrics.
# Vault's telemetry documentation requires read and list on sys/metrics for the
# scrape token when unauthenticated metrics access is disabled (the default).
path "sys/metrics" {
  capabilities = ["read", "list"]
}

# Allow load balancers and Prometheus blackbox probes to read cluster health
# (seal status of the active node and whether a standby node is ready to serve).
path "sys/health" {
  capabilities = ["read"]
}

# Allow the scraper token to renew itself before its short TTL expires.
# Renewal only extends the token's own lifetime; it cannot create or revoke tokens.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
