# Database credentials as code — Terraform (hashicorp/vault provider ~> 4.0)
# Mount (explicit lease TTLs), PostgreSQL connection, dynamic role (1h/24h), static role
# (24h rotation), password policy and the three policies from ../policies/.
#
# Prerequisites: the PostgreSQL server already has vault_admin (CREATEROLE) and app_static
# (see ../config/postgres-setup.sql), and Vault can reach <DB_HOST>:5432 over TLS.
#
#   export VAULT_ADDR="<VAULT_ADDR>"
#   export VAULT_TOKEN="<TOKEN>"
#   export TF_VAR_vault_addr="$VAULT_ADDR"
#   export TF_VAR_db_host="<DB_HOST>"
#   export TF_VAR_db_password="<DB_PASSWORD>"
#   terraform init && terraform plan && terraform apply
#
# SECURITY: the root database password and the connection URL are written to Terraform state.
# Use an encrypted remote backend with restricted access; never commit state or plan files.
# Run `vault write -f database/rotate-root/postgres` after the first apply (or set
# rotation_period below) so the initial password stops working.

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

variable "db_host" {
  description = "PostgreSQL host reachable from the Vault server"
  type        = string
}

variable "db_name" {
  description = "Application database name"
  type        = string
  default     = "appdb"
}

variable "db_user" {
  description = "Dedicated Vault root user on the database (CREATEROLE)"
  type        = string
  default     = "vault_admin"
}

variable "db_password" {
  description = "Initial password for the Vault root user; rotated by Vault after first apply"
  type        = string
  sensitive   = true
  # No default on purpose: supply via TF_VAR_db_password.
}

variable "static_app_user" {
  description = "Existing database user adopted by the static role"
  type        = string
  default     = "app_static"
}

# Password policy applied to root rotation and generated passwords (24 chars, 4 charsets).
resource "vault_password_policy" "db_passwords" {
  name = "db-passwords"
  policy = <<-EOT
    length = 24
    rule "charset" {
      charset = "abcdefghijklmnopqrstuvwxyz"
    }
    rule "charset" {
      charset = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    }
    rule "charset" {
      charset = "0123456789"
    }
    rule "charset" {
      charset = "!@#$%^&*()-_=+"
    }
  EOT
}

# Database secrets engine mount. 1h default / 24h maximum lease TTL.
resource "vault_mount" "database" {
  path                      = "database"
  type                      = "database"
  description               = "Dynamic database credentials"
  default_lease_ttl_seconds = 3600   # 1h
  max_lease_ttl_seconds     = 86400  # 24h
}

# Connection named "postgres". allowed_roles lists exactly the roles that may use it.
resource "vault_database_secret_backend_connection" "postgres" {
  backend         = vault_mount.database.path
  name            = "postgres"
  allowed_roles   = ["app-readonly", "app-static"]
  password_policy = vault_password_policy.db_passwords.name

  root_rotation_statements = [
    "ALTER ROLE \"{{username}}\" WITH PASSWORD '{{password}}';",
  ]

  postgresql {
    connection_url = "postgresql://{{username}}:{{password}}@${var.db_host}:5432/${var.db_name}?sslmode=require"
    username       = var.db_user
    password       = var.db_password
  }
}

# Dynamic role: SELECT-only users, 1h default TTL, 24h max TTL.
resource "vault_database_secret_backend_role" "app_readonly" {
  backend = vault_mount.database.path
  name    = "app-readonly"
  db_name = vault_database_secret_backend_connection.postgres.name

  creation_statements = [
    "CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}';",
    "GRANT SELECT ON ALL TABLES IN SCHEMA public TO \"{{name}}\";",
  ]
  revocation_statements = [
    "DROP ROLE IF EXISTS \"{{name}}\";",
  ]
  rollback_statements = [
    "DROP ROLE IF EXISTS \"{{name}}\";",
  ]
  renew_statements = [
    "ALTER ROLE \"{{name}}\" VALID UNTIL '{{expiration}}';",
  ]

  default_ttl = 3600  # 1h
  max_ttl     = 86400 # 24h
}

# Static role: Vault owns app_static's password and rotates it every 24h (86400s).
resource "vault_database_secret_backend_static_role" "app_static" {
  backend         = vault_mount.database.path
  name            = "app-static"
  db_name         = vault_database_secret_backend_connection.postgres.name
  username        = var.static_app_user
  rotation_period = 86400 # 24h (minimum 5s)
  rotation_statements = [
    "ALTER ROLE \"{{name}}\" WITH PASSWORD '{{password}}';",
  ]
}

# Application policy: dynamic creds for app-readonly only (same as ../policies/db-app-readonly.hcl).
resource "vault_policy" "db_app_readonly" {
  name   = "db-app-readonly"
  policy = <<-EOT
    # Dynamic credential endpoint for role app-readonly.
    path "database/creds/app-readonly" {
      capabilities = ["read"]
    }
  EOT
}

# Application policy: static creds for app-static only (same as ../policies/db-app-static.hcl).
resource "vault_policy" "db_app_static" {
  name   = "db-app-static"
  policy = <<-EOT
    # Static credential endpoint for role app-static.
    path "database/static-creds/app-static" {
      capabilities = ["read"]
    }
  EOT
}

output "db_connection_name" {
  description = "Name of the database connection (use as db_name in roles)"
  value       = vault_database_secret_backend_connection.postgres.name
}

output "dynamic_role_name" {
  description = "Dynamic role whose credentials are read at database/creds/<name>"
  value       = vault_database_secret_backend_role.app_readonly.name
}

output "static_role_name" {
  description = "Static role whose credentials are read at database/static-creds/<name>"
  value       = vault_database_secret_backend_static_role.app_static.name
}
