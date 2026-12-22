# Operator policy: manage userpass accounts (create, inspect, update, delete, list).
# Intended for the identity team or a break-glass operator token. It grants nothing on any
# other auth method, secrets engine or system path.

# Collection path: `vault list auth/userpass/users` (LIST on the users collection).
path "auth/userpass/users" {
  capabilities = ["list"]
}

# Individual user entries (auth/userpass/users/<username>): create a user, rotate a password
# by re-writing the entry, change policies/TTLs, read metadata, delete leavers.
# Reading a user never returns the password or its hash.
path "auth/userpass/users/*" {
  capabilities = ["create", "read", "update", "delete"]
}
