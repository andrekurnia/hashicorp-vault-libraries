# policies/tenant-admin.hcl
# Vault Enterprise tenant administrator policy (namespace-relative).
#
# Write this policy INSIDE the tenant namespace, for example:
#   VAULT_NAMESPACE=tenant-a vault policy write tenant-admin tenant-admin.hcl
#
# Every path here is relative to the namespace where the policy lives. The sys
# paths below therefore grant control over the tenant's own mounts, auth
# methods, ACL policies, leases, quotas, and audit devices only; they do not
# grant access to cluster-wide restricted sys endpoints (seal, replication,
# raw storage), which remain root-namespace only.
#
# Note: a tenant admin can create auth methods and write ACL policies inside
# the namespace, so this policy is equivalent to full administrative control of
# the tenant's Vault environment. Delegate it only to trusted tenant owners.

# List this namespace's secret mounts.
path "sys/mounts" {
  capabilities = ["read"]
}

# Enable, tune, and disable secret engines inside this namespace only.
path "sys/mounts/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List this namespace's auth methods.
path "sys/auth" {
  capabilities = ["read"]
}

# Enable, tune, and disable auth methods inside this namespace only.
path "sys/auth/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List ACL policies in this namespace.
path "sys/policies/acl" {
  capabilities = ["list"]
}

# Create, read, update, and delete ACL policies in this namespace only.
path "sys/policies/acl/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# Look up, renew, and revoke leases issued inside this namespace.
path "sys/leases/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List rate-limit quotas that apply to this namespace.
path "sys/quotas/rate-limit" {
  capabilities = ["list"]
}

# Create, read, update, and delete rate-limit quotas scoped to this namespace's
# own paths (quotas that belong to a parent or sibling namespace are rejected
# by Vault regardless of policy).
path "sys/quotas/rate-limit/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List lease-count quotas that apply to this namespace.
path "sys/quotas/lease-count" {
  capabilities = ["list"]
}

# Create, read, update, and delete lease-count quotas for this namespace's own
# paths. Set max_leases explicitly; an omitted or zero value is not useful.
path "sys/quotas/lease-count/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# Read this namespace's audit devices.
path "sys/audit" {
  capabilities = ["read"]
}

# Enable, tune, and disable audit devices from within this namespace so the
# tenant keeps its own audit trail. Devices enabled here belong to the tenant.
path "sys/audit/*" {
  capabilities = ["create", "read", "update", "delete"]
}
