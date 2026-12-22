# Operator policy: manage the GitHub auth method (mount config and team/user policy maps).
# It grants nothing on secrets engines and nothing on other auth methods.

# Mount configuration (GitHub organization, optional organization_id, base_url, token TTLs).
path "auth/github/config" {
  capabilities = ["create", "read", "update"]
}

# List team mapping keys: `vault list auth/github/map/teams`.
path "auth/github/map/teams" {
  capabilities = ["list"]
}

# Team mappings (auth/github/map/teams/<team-slug>): create, inspect, update, delete.
path "auth/github/map/teams/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List user mapping keys: `vault list auth/github/map/users`.
path "auth/github/map/users" {
  capabilities = ["list"]
}

# User mappings (auth/github/map/users/<username>): create, inspect, update, delete.
path "auth/github/map/users/*" {
  capabilities = ["create", "read", "update", "delete"]
}
