# Offline root custodian policy for the root mount (pki/).
# The root key must exist only to sign intermediate CA CSRs. This policy grants exactly
# one write operation (sign-intermediate) plus reading the root certificate.
# Keep it on a break-glass token, not on an application or CI identity.

# Sign an intermediate CSR with the root issuer. `vault write pki/root/sign-intermediate`
# is a POST (create/update). Use it only for a reviewed CSR with an explicit ttl.
path "pki/root/sign-intermediate" {
  capabilities = ["create", "update"]
}

# Read the root CA certificate (default issuer) to compare fingerprints / build the chain.
path "pki/cert/ca" {
  capabilities = ["read"]
}

# Read the root issuer metadata (name, serial, not_after, usage).
path "pki/issuer/default" {
  capabilities = ["read"]
}
