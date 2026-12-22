# Application policy: request a leased service account key for ONE roleset.
#
# The `app-key` roleset is a service_account_key roleset. Reading
# gcp/roleset/app-key/key returns a JSON service account key for the roleset's
# service account, under a lease whose TTL is bounded by gcp/config ttl/max_ttl
# (1h / 4h in config/config-root.json). Because a key file is a longer-lived
# credential than an access token, keep this policy separate from the
# access-token policy so only workloads that truly need a key receive one.
#
# Least privilege: one capability on one path.

# Generate a service account key for the app-key roleset.
# The HTTP API is GET /v1/gcp/roleset/:name/key, so this needs `read`.
path "gcp/roleset/app-key/key" {
  capabilities = ["read"]
}
