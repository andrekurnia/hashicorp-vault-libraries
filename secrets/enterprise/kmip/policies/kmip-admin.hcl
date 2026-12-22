# policies/kmip-admin.hcl
# Vault Enterprise KMIP operator ACL policy: configure the KMIP secrets engine
# listener, scopes, roles, and named CAs, without encoding or decrypting data
# with client credentials.
#
# Write it and bind it to a short-lived operator token:
#   vault policy write kmip-admin kmip-admin.hcl
#   vault token create -policy=kmip-admin -ttl=1h -renewable=false

# Read and update the KMIP listener configuration (listen addresses, TLS
# settings, server hostnames). KMIP has no createable "config" object; it is a
# singleton endpoint written on first use.
path "kmip/config" {
  capabilities = ["read", "update"]
}

# Read the legacy KMIP CA certificate (public certificates only).
path "kmip/ca" {
  capabilities = ["read"]
}

# Generate, import, read, and delete named KMIP CAs (Vault 2.0+).
path "kmip/ca/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List named KMIP listeners (Vault 2.0+).
path "kmip/listener" {
  capabilities = ["list"]
}

# Create, read, update, and delete named KMIP listeners (Vault 2.0+).
path "kmip/listener/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List KMIP scopes.
path "kmip/scope" {
  capabilities = ["list"]
}

# Create, read, update, delete, and list scopes, roles, and credentials under
# kmip/scope/<scope>/... .
path "kmip/scope/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# Probe the operator token's own capabilities.
path "sys/capabilities-self" {
  capabilities = ["update"]
}

# Look up the operator token's own metadata.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Renew the operator token before its short TTL expires.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
