# policies/payments-app.hcl
# Vault Enterprise Transform least-privilege application policy: the app can
# only encode and decode through its own role name (`payments`). It cannot
# read or change transformations, templates, alphabets, keys, or roles.
#
# Note there is no read capability on any transform path: encode and decode
# are POST/update operations against transform/encode/<role> and
# transform/decode/<role>. Because the transformations allow-list only the
# `payments` role, this token cannot use any other role even if it guesses
# another role name.

# Encode values through the payments role.
path "transform/encode/payments" {
  capabilities = ["update"]
}

# Decode values through the payments role (default decode format).
path "transform/decode/payments" {
  capabilities = ["update"]
}

# Decode with a named decode format (for example transform/decode/payments/last-three).
path "transform/decode/payments/*" {
  capabilities = ["update"]
}

# Look up the application token's own metadata.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Renew the application token within its TTL.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
