# Application policy: request a short-lived OAuth2 access token for ONE roleset.
#
# The `app-token` roleset is an access_token roleset bound to a GCP project and
# a small set of IAM bindings (see config/bindings-app.hcl). Reading
# gcp/roleset/app-token/token returns an OAuth2 access token for the roleset's
# service account. The token is short-lived (~1 hour), non-renewable and
# non-revocable, so nothing else is granted.
#
# Least privilege: one capability on one path. Roleset administration,
# gcp/config (including rotate-root) and the service account key endpoint
# (gcp/roleset/app-key/key) stay with operators and other policies.

# Generate an OAuth2 access token for the app-token roleset.
# The HTTP API is GET /v1/gcp/roleset/:name/token, so this needs `read`.
path "gcp/roleset/app-token/token" {
  capabilities = ["read"]
}
