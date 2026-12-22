# policies/rekey-operator.hcl
# Vault Enterprise recovery-key rekey operator policy (least privilege).
#
# Covers ONLY the recovery-key rekey ceremony endpoints:
#   /sys/rekey-recovery-key/init     start, read progress, cancel
#   /sys/rekey-recovery-key/update   submit one recovery key share
#   /sys/rekey-recovery-key/verify   verify new shares when require_verification is on
#   /sys/rekey/recovery-key-backup   retrieve or delete the PGP-encrypted backup
#
# All of these are restricted endpoints: the caller needs the root token or
# "sudo" on the EXACT path, which is why every block below carries sudo with an
# explaining comment directly above it.
#
# This policy does not grant mount, sealwrap/rewrap, or cluster seal endpoints;
# pair it with policies/seal-wrap-operator.hcl only if one operator needs both.
# Note: recovery-key rekey applies to seals that support recovery keys (HSM /
# auto-unseal). On Shamir-sealed clusters the barrier rekey endpoints
# (/sys/rekey/*) are used instead and are intentionally not granted here.

# Read seal-status so the operator can confirm the seal type before starting.
path "sys/seal-status" {
  capabilities = ["read"]
}

# Start a recovery-key rekey (POST), read progress (GET), or cancel (DELETE).
# Restricted endpoint: root or sudo on this exact path is required.
path "sys/rekey-recovery-key/init" {
  capabilities = ["read", "update", "delete", "sudo"]
}

# Submit one recovery key share with key and nonce. Restricted endpoint: sudo required.
path "sys/rekey-recovery-key/update" {
  capabilities = ["update", "sudo"]
}

# Verify the newly generated recovery key shares when require_verification was
# set at init (GET progress, POST submit share, DELETE cancel verification).
# Restricted endpoint: sudo is required on this exact path.
path "sys/rekey-recovery-key/verify" {
  capabilities = ["read", "update", "delete", "sudo"]
}

# Retrieve (GET) or delete (DELETE) the PGP-encrypted backup of the recovery
# key shares created with backup=true. Restricted endpoint: sudo is required.
path "sys/rekey/recovery-key-backup" {
  capabilities = ["read", "delete", "sudo"]
}
