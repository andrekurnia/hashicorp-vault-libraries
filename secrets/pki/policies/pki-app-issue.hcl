# Workload policy: request a leaf certificate from the intermediate CA.
# The workload may issue/sign ONLY with the "web" role (24h default TTL, 30d max TTL,
# *.example.com only). It cannot revoke, create roles, read the CA private key or tidy.

# PKI issue endpoint for role "web": Vault generates the key pair and returns
# certificate + private key + chain. POST maps to create/update capabilities.
path "pki_int/issue/web" {
  capabilities = ["create", "update"]
}

# PKI sign endpoint for role "web": the workload keeps its own private key and submits a CSR.
path "pki_int/sign/web" {
  capabilities = ["create", "update"]
}

# CA chain of the intermediate mount (PEM), so clients can build the full chain to serve.
path "pki_int/cert/ca_chain" {
  capabilities = ["read"]
}

# Certificate Revocation List of the intermediate mount, for clients that verify revocation.
path "pki_int/cert/crl" {
  capabilities = ["read"]
}
