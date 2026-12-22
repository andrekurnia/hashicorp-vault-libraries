# policies/prod-data-admin.hcl
# Vault Enterprise demo ACL policy for the Sentinel walkthrough.
#
# This policy deliberately grants the operations needed to delete production
# KV v2 data, so that the walkthrough can show the Sentinel EGP
# (config/deny-prod-delete.sentinel) denying deletes that the ACL layer would
# allow. Do not use it for real workloads; applications should use
# app-readonly.hcl instead.

# Full data-plane access (including delete) to production KV v2 values.
path "secret/data/prod/*" {
  capabilities = ["create", "read", "update", "patch", "delete"]
}

# Soft delete of specific versions (KV v2 update operation).
path "secret/delete/prod/*" {
  capabilities = ["update"]
}

# Undelete of specific versions (KV v2 update operation).
path "secret/undelete/prod/*" {
  capabilities = ["update"]
}

# Permanent destruction of specific versions (irreversible, KV v2 update).
path "secret/destroy/prod/*" {
  capabilities = ["update"]
}

# Read, list, and delete version metadata for production secrets.
path "secret/metadata/prod/*" {
  capabilities = ["read", "list", "delete"]
}

# Non-production staging data may also be deleted. The EGP is attached only to
# production paths, so deletes here pass both the ACL and Sentinel layers and
# show that the guardrail is scoped to production.
path "secret/data/staging/*" {
  capabilities = ["create", "read", "update", "patch", "delete"]
}

# Version metadata for staging data.
path "secret/metadata/staging/*" {
  capabilities = ["read", "list", "delete"]
}

# Look up the calling token's own metadata.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Renew the calling token within its TTL.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
