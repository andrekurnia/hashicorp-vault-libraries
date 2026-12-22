# Operator policy: manage trusted CA roles, CRLs and mount settings for the cert auth method.
# It grants nothing on secrets engines and nothing on other auth methods.

# Trusted certificate roles (auth/cert/certs/<name>): create, inspect, update, delete.
# Each role pins one CA certificate plus the allowed subject/SAN constraints.
path "auth/cert/certs/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List certificate role names: `vault list auth/cert/certs`.
path "auth/cert/certs" {
  capabilities = ["list"]
}

# CRLs (auth/cert/crls/<name>): publish a CRL or CRL distribution URL, replace it, remove it.
path "auth/cert/crls/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List CRL names: `vault list auth/cert/crls`.
path "auth/cert/crls" {
  capabilities = ["list"]
}

# Mount-level settings (binding behaviour, OCSP cache size) — read and update only.
path "auth/cert/config" {
  capabilities = ["read", "update"]
}
