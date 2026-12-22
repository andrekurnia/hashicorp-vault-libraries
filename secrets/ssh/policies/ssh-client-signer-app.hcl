# Application policy: sign an SSH public key into a short-lived user certificate
# using the CA-mode mount `ssh-client-signer`.
#
# The `linux-admins` role is CA-backed (key_type = "ca",
# allow_user_certificates = true) and restricts certificates to the principals
# and extensions in config/role-linux-admins.json (ttl 30m, max_ttl 2h).
#
# Signing returns a certificate, never a private key: the operator keeps their
# own key pair and Vault only certifies the public half. The CA private key
# never leaves Vault.
#
# Least privilege: two capabilities on one sign path. CA configuration
# (ssh-client-signer/config/ca), role configuration and mount tuning stay with
# operators.

# Sign a user public key with the linux-admins role. Signing is a POST
# (POST /v1/ssh-client-signer/sign/:name) and the SSH engine expects BOTH
# `create` and `update` policy capabilities to sign and update SSH keys.
path "ssh-client-signer/sign/linux-admins" {
  capabilities = ["create", "update"]
}
