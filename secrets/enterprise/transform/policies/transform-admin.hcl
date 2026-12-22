# policies/transform-admin.hcl
# Vault Enterprise Transform operator ACL policy: configure roles, templates,
# alphabets, transformations and tokenization key versions, without being able
# to encode or decode application data through a role.
#
# Write it and bind it to a short-lived operator token:
#   vault policy write transform-admin transform-admin.hcl
#   vault token create -policy=transform-admin -ttl=1h -renewable=false

# Create, read, update, and delete roles (transform/role/<name>).
path "transform/role/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List roles.
path "transform/role" {
  capabilities = ["list"]
}

# Manage transformations under their type prefixes
# (transform/transformations/fpe/<name>, .../masking/<name>, .../tokenization/<name>).
path "transform/transformations/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# Read and delete a transformation by name; transformations are also created
# through the types above.
path "transform/transformation/*" {
  capabilities = ["read", "update", "delete"]
}

# List transformations.
path "transform/transformation" {
  capabilities = ["list"]
}

# Create, read, update, and delete templates.
path "transform/template/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List templates.
path "transform/template" {
  capabilities = ["list"]
}

# Create, read, update, and delete alphabets.
path "transform/alphabet/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List alphabets.
path "transform/alphabet" {
  capabilities = ["list"]
}

# Manage external tokenization stores (only needed for database-backed stores).
path "transform/stores/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List tokenization stores.
path "transform/stores" {
  capabilities = ["list"]
}

# Rotate, configure, trim, and inspect tokenization key versions.
path "transform/tokenization/keys/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List tokenization key rings.
path "transform/tokenization/keys" {
  capabilities = ["list"]
}

# Re-wrap existing ciphertext after a transformation change (FF3-1 to FF1, or
# to a new key version).
path "transform/rewrap/*" {
  capabilities = ["update"]
}

# Read the public wrapping key (used for convergent tokenization).
path "transform/wrapping_key" {
  capabilities = ["read"]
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
