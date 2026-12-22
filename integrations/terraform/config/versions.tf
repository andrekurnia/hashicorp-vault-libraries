# versions.tf — Terraform and provider version constraints for the Vault app stack.
#
# - Terraform 1.5 or later is required. Everything in this module uses syntax and
#   functions available since 1.5 (jsonencode, nonsensitive, sensitive variables).
# - hashicorp/vault ~> 4.0 pins the provider to any 4.x release. The configuration uses
#   only arguments that exist in 4.x: vault_mount, vault_policy,
#   vault_approle_auth_backend_role, vault_kv_secret_v2, data.vault_auth_backend and
#   data.vault_kv_secret_v2.
#
# Version-sensitive alternatives (see README.md, "State and secret material"):
#   - data_json_wo + data_json_wo_version on vault_kv_secret_v2 keep the secret out of
#     state, but need provider 5.x AND Terraform 1.11+ (write-only arguments). The
#     attribute does not exist in provider 4.x.
#   - ephemeral "vault_kv_secret_v2" (provider 5.x, Terraform 1.10+) replaces the
#     data source without writing the value to state.
# Confirm the provider and Terraform versions available in your environment before
# changing these constraints.

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "~> 4.0"
    }
  }

  # State backend: this module stores secret values in Terraform state when it creates
  # vault_kv_secret_v2 resources or reads data.vault_kv_secret_v2. The default backend is
  # a plain local file (terraform.tfstate, ignored by config/.gitignore) and is fine for
  # the in-memory dev-server walkthrough only. For anything shared, configure a remote
  # backend with encryption at rest and locking, for example an S3 or GCS bucket with
  # versioning and server-side encryption or a Terraform Cloud workspace. The exact
  # backend block is environment-specific; keep its credentials out of this repository.
  # backend "s3" {
  #   bucket         = "<STATE_BUCKET>"
  #   key            = "vault/app/terraform.tfstate"
  #   region         = "<AWS_REGION>"
  #   encrypt        = true
  #   dynamodb_table = "<LOCK_TABLE>"
  # }
}
