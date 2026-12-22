# Key administrator policy: lifecycle of the transit keys "orders" and "signing-key".
# Rotation, version floors and deletion. This policy grants NO encrypt/decrypt access,
# so a key administrator cannot read data protected by the keys.
# Delete only works after `deletion_allowed=true` is set through the key's config path.

# Create / read / update the "orders" key; delete is accepted only once deletion_allowed=true.
path "transit/keys/orders" {
  capabilities = ["create", "read", "update", "delete"]
}

# Rotate the "orders" key: adds a new key version to the ring.
path "transit/keys/orders/rotate" {
  capabilities = ["update"]
}

# Tune "orders": min_decryption_version, min_encryption_version, deletion_allowed,
# auto_rotate_period. Read shows the current tunables.
path "transit/keys/orders/config" {
  capabilities = ["read", "update"]
}

# Create / read / update the ed25519 "signing-key" used for sign and verify.
path "transit/keys/signing-key" {
  capabilities = ["create", "read", "update", "delete"]
}

# Rotate the "signing-key" (new signing key version; old signatures still verify).
path "transit/keys/signing-key/rotate" {
  capabilities = ["update"]
}

# Tune "signing-key": version floors and deletion_allowed.
path "transit/keys/signing-key/config" {
  capabilities = ["read", "update"]
}

# Create / read / update the derived "payments" key (derived=true, one effective key per context).
path "transit/keys/payments" {
  capabilities = ["create", "read", "update", "delete"]
}

# Rotate the derived "payments" key: a new version derives new per-context keys.
path "transit/keys/payments/rotate" {
  capabilities = ["update"]
}

# Tune "payments": version floors and deletion_allowed.
path "transit/keys/payments/config" {
  capabilities = ["read", "update"]
}

# List transit key names on the mount (names only).
path "transit/keys" {
  capabilities = ["list"]
}
