# Token operations (auditor) policy: inspect and revoke tokens without ever
# reading secret data and without needing the root token.
# Intended for human operators or a break-glass persona only.
# Note: the built-in `default` policy already lets a token look up, renew and
# revoke ITSELF (auth/token/lookup-self, renew-self, revoke-self); nothing here
# duplicates that self-service.

# List token accessors (handles, not token IDs) so an operator can pick one to inspect or revoke.
# The endpoint is root-protected and lists every token handle, so this human-only block needs sudo.
path "auth/token/accessors" {
  capabilities = ["list", "sudo"]
}

# Look up a token's metadata (TTL, policies, display name) by its accessor.
# The request body carries the accessor, which is why the capability is update.
path "auth/token/lookup-accessor" {
  capabilities = ["update"]
}

# Look up a token's metadata when the token ID itself is known.
path "auth/token/lookup" {
  capabilities = ["update"]
}

# Revoke one token and its children using only its accessor.
# No token value is needed, so a leaked token can be killed by handle.
path "auth/token/revoke-accessor" {
  capabilities = ["update"]
}

# Revoke a token (and its children and their leases) when the token ID is known.
path "auth/token/revoke" {
  capabilities = ["update"]
}
