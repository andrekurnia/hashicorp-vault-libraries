# Application policy: read one Azure role's leased credentials from the azure mount.
#
# The `app-reader` role creates a temporary Azure AD application + service
# principal, assigns it the Azure RBAC roles named in the role (Reader on one
# resource group), and returns its client_id and client_secret under a lease
# bounded by the role's ttl / max_ttl.
#
# Least privilege: one capability on one path. Role administration,
# azure/config (including rotate-root), lease renewal and role listing stay
# with operators.

# Issue credentials for the app-reader role. The HTTP API is
# GET /v1/azure/creds/:name, so generating credentials needs `read` - not
# create or update.
path "azure/creds/app-reader" {
  capabilities = ["read"]
}
