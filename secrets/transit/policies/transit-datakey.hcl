# Envelope-encryption policy: generate data keys wrapped by the "orders" transit key.
# The workload encrypts its data locally with the data key and stores the wrapped key
# (ciphertext) next to the data. "plaintext" returns the raw data key in the response;
# prefer "wrapped" and unwrap only in memory when needed.
# No rotate, no config, no delete; datakey generation is a POST so it needs "update".

# Generate a data key and receive both the plaintext key (base64) and its wrapped ciphertext.
path "transit/datakey/plaintext/orders" {
  capabilities = ["update"]
}

# Generate a data key wrapped by "orders" only (no plaintext returned).
path "transit/datakey/wrapped/orders" {
  capabilities = ["update"]
}

# Read key metadata to know the current key version (optional, read-only).
path "transit/keys/orders" {
  capabilities = ["read"]
}
