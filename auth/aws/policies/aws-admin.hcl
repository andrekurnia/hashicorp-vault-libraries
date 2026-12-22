# Operator policy: manage the AWS auth method (roles, client settings, cross-account STS roles).
# It grants nothing on secrets engines and nothing on other auth methods.

# Roles (auth/aws/role/<name>): create, inspect, update, delete.
# Updating a role rewrites its constraints, policies and TTLs.
path "auth/aws/role/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List role names: `vault list auth/aws/roles`.
path "auth/aws/roles" {
  capabilities = ["list"]
}

# Client settings: static AWS credentials (if used), endpoints, and the required
# X-Vault-AWS-IAM-Server-ID header value. Reading returns no secret key material.
path "auth/aws/config/client" {
  capabilities = ["read", "update"]
}

# Rotate the static AWS access key stored in config/client (when static credentials are used).
path "auth/aws/config/rotate-root" {
  capabilities = ["update"]
}

# Cross-account STS roles (auth/aws/config/sts/<account_id>): the role Vault assumes in
# another AWS account to validate principals there.
path "auth/aws/config/sts/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List cross-account STS roles: `vault list auth/aws/config/sts`.
path "auth/aws/config/sts" {
  capabilities = ["list"]
}
