# Application policy: obtain short-lived, SELECT-only dynamic database credentials.
# The ONLY permitted call is `vault read database/creds/app-readonly`, which creates a
# new database user per lease (role default_ttl 1h, max_ttl 24h) and returns its
# username + password. The application cannot read roles, connections or other roles' creds.

# Dynamic credential endpoint for role "app-readonly": read returns username, password and lease.
path "database/creds/app-readonly" {
  capabilities = ["read"]
}
