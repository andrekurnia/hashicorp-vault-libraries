# app-read-config — workload policy written to Vault by Terraform (vault_policy.app_read_config).
#
# This is the policy the application's own AppRole role `app` carries. It is deliberately
# separate from the Terraform runner policy (policies/terraform-app.hcl): the runner
# configures Vault, the workload only reads one secret. Terraform manages this policy's
# text from this file, so edits belong here and reach Vault on the next `terraform apply`.
#
# Kv-app is the KV v2 mount created by config/main.tf (path "kv-app", version 2). KV v2
# keeps values and metadata on separate API paths: "kv-app/data/..." returns the values,
# "kv-app/metadata/..." returns versions and custom metadata (never values).

# KV v2 data path: read the current version of the application config secret.
path "kv-app/data/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata path: read version history and metadata for the same secret (no values).
path "kv-app/metadata/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata directory: list secret key names under app/ (names only).
path "kv-app/metadata/app" {
  capabilities = ["list"]
}
