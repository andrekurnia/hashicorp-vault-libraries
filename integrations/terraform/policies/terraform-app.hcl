# terraform-app — policy for the identity that RUNS Terraform (the runner).
#
# Terraform is not a workload: it is a deployment pipeline or an operator workstation that
# configures Vault. This policy is the least privilege that still lets
# `terraform apply` and `terraform destroy` manage the four objects in config/main.tf:
#
#   vault_mount.kv_app                  -> sys/mounts/kv-app, sys/mounts/kv-app/tune
#   vault_policy.app_read_config        -> sys/policies/acl/app-read-config
#   vault_approle_auth_backend_role.app -> auth/approle/role/app, .../role-id
#   vault_kv_secret_v2.app_config       -> kv-app/data/app/config
#   data.vault_auth_backend.approle     -> sys/auth/approle          (read only)
#   data.vault_kv_secret_v2.app_config  -> kv-app/data/app/config    (read, same path)
#
# The paths below mirror the API calls the hashicorp/vault provider makes for each
# resource (verified against the provider source). Nothing else is granted: no other
# mounts, no other policies, no other AppRole roles, no token endpoints, no sudo, no
# wildcard. Apply this policy to a dedicated runner token (or AppRole/Kubernetes auth
# role) — never run Terraform with a root token outside a throwaway dev server.

# Auth method metadata: the data "vault_auth_backend" "approle" block reads
# GET sys/auth/approle to confirm the approle mount exists and to pick up its path.
path "sys/auth/approle" {
  capabilities = ["read"]
}

# KV v2 mount lifecycle for the dedicated application mount:
# POST sys/mounts/kv-app (create/update), GET (refresh), DELETE (unmount on destroy).
path "sys/mounts/kv-app" {
  capabilities = ["create", "read", "update", "delete"]
}

# KV v2 mount tuning: the default_lease_ttl_seconds and max_lease_ttl_seconds arguments
# are written through POST sys/mounts/kv-app/tune and read back with GET.
path "sys/mounts/kv-app/tune" {
  capabilities = ["read", "update"]
}

# Policy lifecycle for the single workload policy this configuration manages:
# PUT/GET/DELETE sys/policies/acl/app-read-config.
path "sys/policies/acl/app-read-config" {
  capabilities = ["create", "read", "update", "delete"]
}

# AppRole role lifecycle for the single workload role `app`:
# POST/GET/DELETE auth/approle/role/app (role settings and TTLs).
path "auth/approle/role/app" {
  capabilities = ["create", "read", "update", "delete"]
}

# AppRole role-id of the same role: read on every refresh, and update only when
# var.app_role_id pins a specific value.
path "auth/approle/role/app/role-id" {
  capabilities = ["read", "update"]
}

# KV v2 data for exactly one secret: kv-app/app/config is stored at the API path
# kv-app/data/app/config. Both vault_kv_secret_v2 and the data source read this path;
# create/update writes the secret, delete soft-deletes the latest version on destroy.
# A custom_metadata block would additionally need create/read/update/delete on
# "kv-app/metadata/app/config" — not granted because config/main.tf does not use it.
path "kv-app/data/app/config" {
  capabilities = ["create", "read", "update", "delete"]
}
