# Lease administrator policy: inspect, renew and revoke leases.
# Intended for an operator group or a break-glass persona, not for applications.
# It never grants access to secret data — only to leases on sys/leases/*.

# Look up one lease by ID (the lease_id is sent in the POST body).
path "sys/leases/lookup" {
  capabilities = ["update"]
}

# List lease IDs under a prefix, e.g. `vault list sys/leases/lookup/database/creds/app`.
path "sys/leases/lookup/*" {
  capabilities = ["list"]
}

# Renew a lease before its TTL expires (increment is capped by the role's max_ttl).
path "sys/leases/renew" {
  capabilities = ["update"]
}

# Revoke a single lease immediately.
path "sys/leases/revoke" {
  capabilities = ["update"]
}

# Revoke every lease under a prefix; used to cut off a compromised credential set.
path "sys/leases/revoke-prefix/*" {
  capabilities = ["update"]
}
