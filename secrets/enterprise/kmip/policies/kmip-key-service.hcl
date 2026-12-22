# policies/kmip-key-service.hcl
# Vault Enterprise KMIP credential-broker ACL policy: lets a credential service
# issue, sign, look up, and revoke client certificates for one scope role
# (`payments/app`) without granting access to any other scope or role.
#
# This is the least-privilege policy for an onboarding service that hands
# KMIP client certificates to applications; applications themselves
# authenticate to the KMIP listener with the issued certificate, not with a
# Vault token.

# Generate a new client certificate and private key for the app role. The
# private key is returned only once, at generation time.
path "kmip/scope/payments/role/app/credential/generate" {
  capabilities = ["update"]
}

# Sign a client CSR for the app role (the private key never leaves the client).
path "kmip/scope/payments/role/app/credential/sign" {
  capabilities = ["update"]
}

# Revoke a client certificate for the app role by serial number or certificate.
path "kmip/scope/payments/role/app/credential/revoke" {
  capabilities = ["update"]
}

# Look up a client certificate by serial number (no private key is available).
path "kmip/scope/payments/role/app/credential/lookup" {
  capabilities = ["read"]
}

# List the serial numbers of issued client certificates for the app role.
path "kmip/scope/payments/role/app/credential" {
  capabilities = ["list"]
}

# Look up the broker token's own metadata.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Renew the broker token within its TTL.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
