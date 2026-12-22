# Operator policy: manage the GCP auth method (roles and mount configuration).
# It grants nothing on secrets engines and nothing on other auth methods.

# IAM and GCE roles (auth/gcp/role/<name>): create, inspect, update, delete.
# The role sub-paths /service-accounts and /labels fall under the same wildcard.
path "auth/gcp/role/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List role names: `vault list auth/gcp/roles`.
path "auth/gcp/roles" {
  capabilities = ["list"]
}

# Mount configuration: Vault's GCP service-account credentials (or ADC), identity aliases,
# metadata settings and custom endpoints. Reading never returns the private key.
path "auth/gcp/config" {
  capabilities = ["create", "read", "update"]
}

# Rotate the service-account key Vault stores in auth/gcp/config.
path "auth/gcp/config/rotate-root" {
  capabilities = ["update"]
}
