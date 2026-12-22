# SecretID delivery (orchestrator) policy: what a trusted delivery service may do
# on behalf of the application — read the RoleID and mint a single SecretID for
# role "app". Nothing else: it cannot log in, read secrets, manage the role or
# touch any other role or auth method. Deliver the generated SecretID to the app
# response-wrapped (`vault write -wrap-ttl=120s -f .../secret-id`).

# Read the RoleID for role "app" so the orchestrator can hand it to the app.
# The RoleID is an identifier, not a credential; the SecretID is the secret half.
path "auth/approle/role/app/role-id" {
  capabilities = ["read"]
}

# Generate a new SecretID for role "app" (POST auth/approle/role/app/secret-id).
# Per-SecretID ttl and num_uses can only tighten the role limits set by the
# operator (secret_id_ttl=5m, secret_id_num_uses=1).
path "auth/approle/role/app/secret-id" {
  capabilities = ["update"]
}
