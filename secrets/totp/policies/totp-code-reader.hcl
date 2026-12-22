# Application policy: generate and validate TOTP codes for ONE enrolled key.
#
# The TOTP seed is stored inside Vault at totp/keys/alice-totp and is never
# returned by reads. Applications call this path instead of holding the shared
# seed: `read` returns the current time-based code, `update` asks Vault to
# validate a code the caller already has and returns valid: true/false. A login
# flow that checks a user-supplied code needs both.
#
# Least privilege: two capabilities on one path. Enrollment, key metadata and
# deletion (totp/keys/<name>) are deliberately not granted here.

# Generate the current TOTP code (GET /v1/totp/code/:name -> read) and
# validate a submitted code (POST /v1/totp/code/:name -> update) for the
# alice-totp key only.
path "totp/code/alice-totp" {
  capabilities = ["read", "update"]
}
