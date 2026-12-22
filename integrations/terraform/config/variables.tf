# variables.tf — inputs for the Vault app stack (config/main.tf).
#
# No Vault token is declared here. The provider takes the token from the VAULT_TOKEN
# environment variable (or an interactive login helper), so it never appears in this
# repository, in a .tfvars file or in shell history.

variable "vault_addr" {
  description = "Vault server address the provider talks to, for example https://<VAULT_ADDR> (http://127.0.0.1:8200 for the local dev-server lab)."
  type        = string

  validation {
    condition     = can(regex("^https?://", var.vault_addr))
    error_message = "vault_addr must start with http:// or https://."
  }
}

variable "app_role_id" {
  description = "Optional fixed role_id for the AppRole role `app`. Leave unset (null) to let Vault generate one; the generated value is stored in state and read back by the provider."
  type        = string
  default     = null
}

variable "app_db_password" {
  description = "Password stored under the `password` key of kv-app/app/config. The default `changeme` is for the disposable lab only; supply a real value with TF_VAR_app_db_password or your secret manager. The value is written to the KV secret and, because vault_kv_secret_v2 uses data_json, also to Terraform state."
  type        = string
  sensitive   = true
  default     = "changeme"
}
