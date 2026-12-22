# Application policy: read the Vault-managed password for ONE Active Directory
# service account from the AD secrets engine (mounted at `ad`).
#
# The `svc-billing` role maps to a pre-existing AD service account. Vault owns
# that account's password: once the role/config ttl has elapsed, the password
# is rotated in AD the next time it is requested, and the response carries the
# current password plus the previous one for cut-over. Callers only ever
# receive the current value.
#
# Least privilege: one capability on one path. Role administration, ad/config,
# rotate-root, rotate-role and library administration stay with operators.
#
# Note: the AD secrets engine is deprecated as of Vault 1.13 and runs in
# maintenance mode; new deployments should use the LDAP secrets engine with
# the Active Directory schema instead.

# Read the current managed password for the svc-billing role
# (GET /v1/ad/creds/:role_name -> read).
path "ad/creds/svc-billing" {
  capabilities = ["read"]
}
