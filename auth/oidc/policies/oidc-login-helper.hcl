# OIDC login helper policy: lets an already-tokenized internal tool ask Vault for an OIDC
# authorization URL (POST auth/oidc/oidc/auth_url) so it can show or redirect a user to the
# provider. The interactive OIDC login itself needs no Vault token: the browser talks to the
# IdP and the CLI/API exchanges the authorization code at auth/oidc/oidc/callback.
# Least privilege: this grants nothing else - no role or config management, no callback,
# no secret access, and it cannot mint a token on its own.

# Request an OIDC authorization URL for a role (POST auth/oidc/oidc/auth_url is a
# create/update-style request; both capabilities are listed because Vault checks either).
path "auth/oidc/oidc/auth_url" {
  capabilities = ["create", "update"]
}
