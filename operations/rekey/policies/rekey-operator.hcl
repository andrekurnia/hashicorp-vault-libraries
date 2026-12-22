# Rekey operator policy: run key-rotation ceremonies (rekey, generate-root) and the storage
# encryption key rotation, and read key/rotation status.
# Intended for a short-lived operator token (-ttl=30m -max-ttl=2h) created at the start of a
# rotation window and revoked when the window closes. Applications and monitoring never get it.
#
# Note on authorization: `vault operator rekey` and `vault operator generate-root` are authorized
# by a quorum of unseal keys (or recovery keys on auto-unseal clusters), not by a token alone,
# and Vault does not require sudo on those endpoints. The grants below let the operator's token
# drive the API/CLI calls; they cannot complete a rekey without the key holders. Only
# sys/rotate is root-protected and needs sudo, and it is the one path where sudo appears.

# Read the storage encryption key status: term, install time and estimated encryption count.
path "sys/key-status" {
  capabilities = ["read"]
}

# Start a rekey (`-init`), read its progress (`-status`) and cancel it (`-cancel`).
path "sys/rekey/init" {
  capabilities = ["read", "update", "delete"]
}

# Submit an existing unseal key share to progress a barrier rekey.
path "sys/rekey/update" {
  capabilities = ["update"]
}

# Read progress of the verification round and submit new shares to commit it (`-verify`).
path "sys/rekey/verify" {
  capabilities = ["read", "update", "delete"]
}

# Retrieve or delete the PGP-encrypted backup of new shares stored in core storage (`-backup`).
path "sys/rekey/backup" {
  capabilities = ["read", "delete"]
}

# Same ceremony for recovery keys on auto-unseal clusters (`-target=recovery`): init/status/cancel.
path "sys/rekey-recovery-key/init" {
  capabilities = ["read", "update", "delete"]
}

# Submit an existing recovery key share to progress a recovery-key rekey.
path "sys/rekey-recovery-key/update" {
  capabilities = ["update"]
}

# Read progress of the recovery-key verification round and commit it with new shares.
path "sys/rekey-recovery-key/verify" {
  capabilities = ["read", "update", "delete"]
}

# Retrieve or delete the PGP-encrypted backup of new recovery keys stored in core storage.
path "sys/rekey-recovery-key/backup" {
  capabilities = ["read", "delete"]
}

# Rotate the storage encryption key now (`vault operator rotate`).
# Vault requires sudo on sys/rotate in addition to update because it is a root-protected endpoint.
path "sys/rotate" {
  capabilities = ["update", "sudo"]
}

# Read and change the automatic key rotation policy (interval, max_operations, enabled).
path "sys/rotate/config" {
  capabilities = ["read", "update"]
}
