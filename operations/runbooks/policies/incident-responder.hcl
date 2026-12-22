# runbooks/policies/incident-responder.hcl
#
# Incident-responder policy: the narrow, auditable set of capabilities needed
# to triage and contain a suspected token or credential compromise without
# holding a root token.
#
# It can read cluster/seal/audit status, list and revoke tokens by accessor or
# value, and revoke leases by prefix. It cannot read secret data, create
# tokens, change policies, manage mounts or manage audit devices.
# Issue it only as a short-lived token (20 minutes or less) during an incident.
#
# Version assumption: Vault OSS 1.15+.

# Read core health during triage (unauthenticated endpoint; the grant is harmless).
path "sys/health" {
  capabilities = ["read"]
}

# Read seal status during triage (unauthenticated endpoint; the grant is harmless).
path "sys/seal-status" {
  capabilities = ["read"]
}

# List enabled audit devices to confirm logging is intact. Listing audit
# devices is root-protected in Vault, so this read requires sudo.
path "sys/audit" {
  capabilities = ["read", "sudo"]
}

# Look up a single lease by ID (PUT sys/leases/lookup with lease_id in the body).
path "sys/leases/lookup" {
  capabilities = ["update"]
}

# List leases under a prefix so outstanding leases can be reviewed before revoking.
path "sys/leases/lookup/*" {
  capabilities = ["list"]
}

# Revoke a single lease by ID (PUT sys/leases/revoke with lease_id in the body).
path "sys/leases/revoke" {
  capabilities = ["update"]
}

# Revoke every lease under a path prefix, e.g. database/creds/app-readonly, to
# cut off credentials already issued to a compromised client.
path "sys/leases/revoke-prefix/*" {
  capabilities = ["update"]
}

# List token accessors so suspected tokens can be identified and revoked by
# accessor without handling raw token values. Vault requires sudo on
# auth/token/accessors in addition to list, so sudo is granted here.
path "auth/token/accessors" {
  capabilities = ["list", "sudo"]
}

# Look up token metadata (policies, TTL, display name) by token value.
path "auth/token/lookup" {
  capabilities = ["update"]
}

# Look up token metadata by accessor — the safe way to inspect a token.
path "auth/token/lookup-accessor" {
  capabilities = ["update"]
}

# Revoke a token by value (vault token revoke "<TOKEN>").
path "auth/token/revoke" {
  capabilities = ["update"]
}

# Revoke a token by accessor (vault token revoke -accessor "<ACCESSOR>").
path "auth/token/revoke-accessor" {
  capabilities = ["update"]
}
