# Enrollment-operator policy: manage exactly ONE TOTP key definition.
#
# Creating the key is where the seed and QR code are produced. The barcode and
# otpauth URL are returned only by the create/update response; later reads
# return non-secret metadata only (issuer, account_name, period, algorithm,
# digits). Updating with generate=true replaces the seed; delete removes it so
# the key stops validating.
#
# Least privilege: one exact key, no wildcard, and no access to totp/code/*.
# Operators who also need to generate or validate codes should hold a separate
# totp-code-reader policy.

# Create, inspect metadata, replace or delete the alice-totp key
# (POST / GET / DELETE /v1/totp/keys/:name).
path "totp/keys/alice-totp" {
  capabilities = ["create", "read", "update", "delete"]
}
