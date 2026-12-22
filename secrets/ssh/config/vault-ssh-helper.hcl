# /etc/vault-ssh-helper.d/config.hcl
# Configuration for vault-ssh-helper on a target host using OTP mode (PAM
# challenge-response). Copy to every host covered by the `linux-otp` role,
# root-owned, mode 0644. This file is a reference snippet; it is not applied
# by this repository.
#
# Verify it on the host with:
#   vault-ssh-helper -verify-only -config=/etc/vault-ssh-helper.d/config.hcl

# Address of the Vault server. Use https in real deployments; the helper
# verifies the server certificate using ca_cert below.
vault_addr = "https://<VAULT_ADDR>"

# Path of the SSH secrets engine mount that issues the OTPs. Must match the
# mount used by the creds request (`ssh-otp/creds/linux-otp`).
ssh_mount_point = "ssh-otp"

# PEM CA certificate used to verify the Vault server's TLS certificate.
ca_cert = "/etc/vault-ssh-helper.d/vault.crt"

# Never disable TLS verification outside a throwaway lab.
tls_skip_verify = false

# Restrict which SSH roles this host accepts OTPs for. Name the roles
# explicitly; do not use a catch-all.
allowed_roles = "linux-otp"
