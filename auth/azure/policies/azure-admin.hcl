# Operator policy: manage the Azure auth method (roles, mount configuration, root rotation).
# It grants nothing on secrets engines and nothing on other auth methods.

# Roles (auth/azure/role/<name>): create, inspect, update, delete.
path "auth/azure/role/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List role names: `vault list auth/azure/role` (singular collection path for this method).
path "auth/azure/role" {
  capabilities = ["list"]
}

# Mount configuration: tenant ID, resource URL, Vault's client ID/secret and retry settings.
# Reading never returns the client secret.
path "auth/azure/config" {
  capabilities = ["create", "read", "update", "delete"]
}

# Rotate the client secret Vault stores in auth/azure/config (Vault-managed root credential).
path "auth/azure/rotate-root" {
  capabilities = ["update"]
}
