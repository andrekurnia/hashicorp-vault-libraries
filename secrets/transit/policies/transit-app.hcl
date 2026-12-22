# Application policy: use the transit key "orders" for crypto operations only.
# Encrypt, decrypt, rewrap and HMAC are all POST calls, so each path needs "update".
# No rotate, no key config, no delete and no key admin operations.
# Note: granting only "update" (not "create") on encrypt/<name> means a missing key
# returns an error instead of being created silently with default settings.

# Encrypt plaintext (base64) with the "orders" key; ciphertext comes back as vault:vN:...
path "transit/encrypt/orders" {
  capabilities = ["update"]
}

# Decrypt ciphertext produced by the "orders" key.
path "transit/decrypt/orders" {
  capabilities = ["update"]
}

# Rewrap ciphertext under the latest key version without exposing plaintext.
path "transit/rewrap/orders" {
  capabilities = ["update"]
}

# Compute an HMAC with the "orders" key ring's HMAC key (default algorithm sha2-256).
path "transit/hmac/orders" {
  capabilities = ["update"]
}

# Read key metadata only: type, latest_version, min_decryption_version, flags.
# The read never returns key material.
path "transit/keys/orders" {
  capabilities = ["read"]
}
