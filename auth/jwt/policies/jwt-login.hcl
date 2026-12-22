# JWT login policy: grants the ability to exchange a signed JSON Web Token for
# a Vault token at auth/jwt/login.
# The login endpoint itself does not require a Vault token — the CI job presents
# its IdP-signed JWT and nothing else. This policy exists only for a caller that
# already holds a Vault token (bootstrap job, operator shell, test harness) and
# must be explicitly allowed to call the login endpoint with that token attached.
# It grants nothing else: no role management, no config access, no secrets.

# Exchange a signed JWT for a Vault token (POST auth/jwt/login is a create-style
# request; both capabilities are listed because Vault checks create/update).
path "auth/jwt/login" {
  capabilities = ["create", "update"]
}
