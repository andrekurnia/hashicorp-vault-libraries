# Application policy: request a single-use one-time SSH password (OTP) for a
# target host using the OTP-mode mount `ssh-otp`.
#
# The `linux-otp` role has key_type = "otp", an explicit allowed user, a
# cidr_list restricting which hosts an OTP may be issued for, port 22, ttl 5m
# and max_ttl 15m (see config/role-linux-otp.json). The OTP is validated on
# the target host by vault-ssh-helper through PAM and expires with its lease.
#
# Least privilege: two capabilities on one creds path. Role configuration,
# zero-address settings and mount tuning stay with operators.

# Issue an OTP for the linux-otp role. The client POSTs to
# /v1/ssh-otp/creds/linux-otp (vault write), so grant create and update.
path "ssh-otp/creds/linux-otp" {
  capabilities = ["create", "update"]
}
