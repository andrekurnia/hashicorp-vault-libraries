# Seal operator (break-glass) policy: seal a node or hand off leadership during an incident.
# Intended for a single-incident token (-ttl=15m -max-ttl=1h) kept in the break-glass vault,
# never for applications or monitoring. There is deliberately NO unseal grant here: sys/unseal
# is an unauthenticated bootstrap endpoint authorized by key material, and with cloud KMS
# auto-unseal it is the node's cloud identity and KMS key that authorize unsealing.

# Seal this node immediately (`vault operator seal`). An auto-unseal node stays sealed until
# its Vault process is restarted, so use this only for a real compromise.
# Vault requires sudo on sys/seal in addition to update because it is a root-protected endpoint.
path "sys/seal" {
  capabilities = ["update", "sudo"]
}

# Hand leadership to a standby during maintenance (`vault operator step-down`). Vault requires
# sudo on sys/step-down in addition to update because it is a root-protected endpoint.
path "sys/step-down" {
  capabilities = ["update", "sudo"]
}

# Read seal state before and after an incident action: sealed flag, seal type, progress.
path "sys/seal-status" {
  capabilities = ["read"]
}

# Read node health to confirm the node is active or standby again after the incident.
path "sys/health" {
  capabilities = ["read"]
}
