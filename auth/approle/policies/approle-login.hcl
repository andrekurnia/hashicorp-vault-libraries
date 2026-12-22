# AppRole login policy: grants the ability to exchange RoleID + SecretID for a
# Vault token at auth/approle/login.
# The login endpoint itself does not require a token, so a process without any
# Vault token can log in. This policy exists for the narrow case where a caller
# that already holds a token (bootstrap job, operator shell, CI step) must be
# explicitly allowed to call the login endpoint with that token attached; it
# grants nothing else — in particular it cannot read the RoleID or generate a
# SecretID (that is the orchestrator policy, secret-id-delivery.hcl).

# Exchange RoleID + SecretID for a token. POST auth/approle/login is a create-style
# request; both capabilities are listed because Vault checks create/update on the
# endpoint for non-idempotent logins.
path "auth/approle/login" {
  capabilities = ["create", "update"]
}
