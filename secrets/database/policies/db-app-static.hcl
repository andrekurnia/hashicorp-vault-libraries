# Application policy: read the managed static password for the existing user mapped to
# the static role "app-static". Vault rotates that password every rotation_period (24h)
# and on `vault write -f database/rotate-role/app-static`, so the application must re-read
# after each rotation. The application cannot trigger rotations or change role settings.

# Static credential endpoint for role "app-static": read returns the current username + password.
path "database/static-creds/app-static" {
  capabilities = ["read"]
}
