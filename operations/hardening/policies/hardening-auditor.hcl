# hardening/policies/hardening-auditor.hcl
#
# Read-only posture-auditor policy for the hardening checklist.
# It can read cluster status, seal state, mounts, auth methods and enabled audit
# devices, and nothing else: no writes, no secret data, no policy management,
# no token management. Use it through a short-lived token (20 minutes is
# plenty for a posture run).
#
# Version assumption: Vault OSS 1.15+.

# Read core health (unauthenticated endpoint; the grant is harmless and lets
# the token call it the same way the CLI does).
path "sys/health" {
  capabilities = ["read"]
}

# Read seal status: sealed/initialized flags, seal type and share count.
path "sys/seal-status" {
  capabilities = ["read"]
}

# List enabled audit devices to confirm that at least two are active. Listing
# audit devices is root-protected in Vault, so this read requires sudo.
path "sys/audit" {
  capabilities = ["read", "sudo"]
}

# List mounted secrets engines together with their lease TTL configuration.
path "sys/mounts" {
  capabilities = ["read"]
}

# List enabled auth methods to confirm which login methods exist.
path "sys/auth" {
  capabilities = ["read"]
}
