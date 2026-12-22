# KV v2 as code — Terraform (hashicorp/vault provider ~> 4.0)
# Shows the mount (with explicit lease TTLs), engine-wide version defaults, one versioned
# secret and the two least-privilege application policies from ../policies/.
#
# Auth comes from the environment (VAULT_ADDR / VAULT_TOKEN or any auth method); never
# hard-code a token or a secret value in this file.
#
#   export VAULT_ADDR="<VAULT_ADDR>"
#   export VAULT_TOKEN="<TOKEN>"
#   terraform init && terraform plan && terraform apply

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "~> 4.0"
    }
  }
}

provider "vault" {
  address = var.vault_addr
}

variable "vault_addr" {
  description = "Vault address, e.g. https://vault.example.internal:8200"
  type        = string
}

variable "app_password" {
  description = "Initial value for the app config secret. Supply via TF_VAR_app_password; never commit it."
  type        = string
  sensitive   = true
  # No default on purpose: the value must come from the caller's environment.
}

# KV v2 mount at secret/. Lease TTLs are explicit for consistency with other mounts;
# remember KV data itself never expires because of these TTLs.
resource "vault_mount" "kv" {
  path                      = "secret"
  type                      = "kv"
  options                   = { version = "2" }
  description               = "KV v2 static configuration secrets"
  default_lease_ttl_seconds = 3600    # 1h
  max_lease_ttl_seconds     = 86400   # 24h
}

# Engine-wide version defaults: keep the last 10 versions, age versions out after 72h,
# and do not force CAS engine-wide (set it per key where automation writes).
resource "vault_kv_secret_backend_v2" "config" {
  mount                = vault_mount.kv.path
  max_versions         = 10
  cas_required         = false
  delete_version_after = 72 * 3600 # 72h in seconds
}

# One versioned secret with CAS supplied explicitly so a stale apply cannot overwrite
# a newer version written by someone else.
resource "vault_kv_secret_v2" "app_config" {
  mount = vault_mount.kv.path
  name  = "app/config"
  cas   = 1 # 0 when creating, then the current version on later applies

  data_json = jsonencode({
    username     = "app"
    password     = var.app_password
    feature_flag = "off"
  })

  custom_metadata = {
    owner    = "payments-team"
    ticket   = "CHG-0000"
    rotation = "manual-quarterly"
  }
}

# Read-only application policy (same content as ../policies/app-read-config.hcl).
resource "vault_policy" "app_read_config" {
  name   = "app-read-config"
  policy = <<-EOT
    # KV v2 data path: read one exact secret.
    path "secret/data/app/config" {
      capabilities = ["read"]
    }
    # KV v2 metadata directory: list key names under app/.
    path "secret/metadata/app" {
      capabilities = ["list"]
    }
  EOT
}

# Service-owner policy (same content as ../policies/app-writer.hcl).
resource "vault_policy" "app_writer" {
  name   = "app-writer"
  policy = <<-EOT
    # KV v2 data path: read, create, update and patch versions under app/.
    path "secret/data/app/*" {
      capabilities = ["create", "update", "patch", "read"]
    }
    # KV v2 metadata: read version history only.
    path "secret/metadata/app/*" {
      capabilities = ["read"]
    }
    # KV v2 metadata directory: list key names under app/.
    path "secret/metadata/app" {
      capabilities = ["list"]
    }
  EOT
}

output "kv_mount_path" {
  description = "Mount path of the KV v2 engine"
  value       = vault_mount.kv.path
}
