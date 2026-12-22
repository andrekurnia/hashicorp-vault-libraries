# policies/seal-wrap-operator.hcl
# Vault Enterprise seal wrap + HSM operator policy (least privilege).
#
# Covers: seal status reads, inspecting mounts, creating/re-tuning mounts with
# the seal_wrap option, and starting/monitoring sys/sealwrap/rewrap.
# Does NOT grant the recovery-key rekey endpoints (see policies/rekey-operator.hcl).
#
# Restricted endpoints require the root token or "sudo" on the EXACT path. The
# comment directly above each sudo block says so explicitly.

# Read seal type (for example pkcs11), initialized, sealed, recovery_seal, n/t.
path "sys/seal-status" {
  capabilities = ["read"]
}

# Read cluster health.
path "sys/health" {
  capabilities = ["read"]
}

# Read license details to confirm Vault Enterprise Plus (HSM) entitlement.
path "sys/license/status" {
  capabilities = ["read"]
}

# List mounts and their seal_wrap flags.
path "sys/mounts" {
  capabilities = ["read"]
}

# Create, inspect, tune, or remove mounts. Creating a mount with
# options.seal_wrap = "true" or tuning a mount is a restricted operation:
# sudo is required on this exact mount path.
path "sys/mounts/*" {
  capabilities = ["create", "read", "update", "delete", "sudo"]
}

# Read rewrap progress (entries.failed/processed/succeeded, is_running) and
# start a background rewrap of all seal-wrapped entries. Restricted endpoint:
# sudo is required for both read and update on sys/sealwrap/rewrap.
path "sys/sealwrap/rewrap" {
  capabilities = ["read", "update", "sudo"]
}
