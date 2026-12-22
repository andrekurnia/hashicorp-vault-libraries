# Self-service policy for the username & password user "alice".
# Attach this policy only to alice's userpass entry: every token alice obtains by logging in
# carries exactly these grants (plus the built-in "default" policy unless you disable it).
# The policy grants no access to secrets: it only lets alice log in and rotate her own password.

# Login endpoint for alice: Vault's userpass login handler needs create + update on this path.
# The username is hard-coded (no wildcard) so alice cannot obtain a token for any other user.
path "auth/userpass/login/alice" {
  capabilities = ["create", "update"]
}

# Self-service password change: update only on alice's own /password sub-path.
# This is the narrowest grant that lets `vault write auth/userpass/users/alice/password ...` succeed.
path "auth/userpass/users/alice/password" {
  capabilities = ["update"]
}
