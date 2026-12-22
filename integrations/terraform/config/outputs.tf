# outputs.tf — outputs for the Vault app stack.
#
# Outputs are the only way values leave this module. Terraform masks any output marked
# sensitive (or derived from a sensitive value) in plan/apply output and in
# `terraform output`; the value still exists in state, so state must be protected.
#
#   terraform output app_config_keys      -> visible: key names only, never values
#   terraform output app_config_password  -> masked; use `terraform output -raw` only in a
#                                            controlled script that feeds another secret store

output "kv_mount_path" {
  description = "Path of the KV v2 mount managed by this configuration."
  value       = vault_mount.kv_app.path
}

output "app_role_name" {
  description = "AppRole role the workload logs in with."
  value       = vault_approle_auth_backend_role.app.role_name
}

output "app_config_keys" {
  description = "Names of the keys stored in kv-app/app/config. The data source value is sensitive, so keys() is unwrapped with nonsensitive() on purpose: only key names are revealed, never values."
  value       = nonsensitive(keys(data.vault_kv_secret_v2.app_config.data))
}

output "app_config_password" {
  description = "Password read back from Vault through the data source at apply time. Sensitive: masked in CLI output, present in state."
  value       = data.vault_kv_secret_v2.app_config.data["password"]
  sensitive   = true
}
