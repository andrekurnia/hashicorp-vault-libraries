# policies/root-namespace-admin.hcl
# Vault Enterprise root-namespace operator policy for tenant administration.
#
# Scope: manage the namespace tree and per-tenant quotas from the ROOT namespace.
# This policy is intentionally NOT bound to tenant admins and grants no access
# to tenant secret data, auth methods, or cluster-wide restricted endpoints
# (seal, replication, raw storage, and similar are excluded).
#
# Paths in this policy are evaluated in the root namespace, where it is written.

# List the namespace tree.
path "sys/namespaces" {
  capabilities = ["list"]
}

# Create, inspect, update, and delete namespaces under the root namespace.
# Delegating tenant admins their own child namespace creation is a separate
# decision: give them a namespace-relative sys/namespaces/* policy instead.
path "sys/namespaces/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List rate-limit quotas defined in the root namespace (covers tenant paths).
path "sys/quotas/rate-limit" {
  capabilities = ["list"]
}

# Create, read, update, and delete per-tenant rate-limit quotas (path = tenant-a/).
path "sys/quotas/rate-limit/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# List lease-count quotas defined in the root namespace.
path "sys/quotas/lease-count" {
  capabilities = ["list"]
}

# Create, read, update, and delete per-tenant lease-count quotas.
path "sys/quotas/lease-count/*" {
  capabilities = ["create", "read", "update", "delete"]
}
