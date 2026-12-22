# Transit as code — Terraform (hashicorp/vault provider ~> 4.0)
# Mount (with explicit lease TTLs), three keys (orders, signing-key, derived payments)
# and the application / key-admin policies from ../policies/.
#
#   export VAULT_ADDR="<VAULT_ADDR>"
#   export VAULT_TOKEN="<TOKEN>"
#   terraform init && terraform plan && terraform apply
#
# Transit issues no leases; the mount TTLs are conventional and keep every mount uniform.
# The keys' material never appears in Terraform state (no key export is enabled).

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

resource "vault_mount" "transit" {
  path                      = "transit"
  type                      = "transit"
  description               = "Transit encryption as a service"
  default_lease_ttl_seconds = 3600   # 1h (conventional; Transit issues no leases)
  max_lease_ttl_seconds     = 86400  # 24h
}

# Primary encryption key: AES-256-GCM with 96-bit nonce, non-derived, not exportable.
resource "vault_transit_secret_backend_key" "orders" {
  backend             = vault_mount.transit.path
  name                = "orders"
  type                = "aes256-gcm96"
  derived             = false
  exportable          = false
  allow_plaintext_backup = false
  min_decryption_version = 1
  min_encryption_version = 0     # 0 = always encrypt with the latest version
  deletion_allowed    = false    # flip to true (and apply) only in a reviewed decommission
  auto_rotate_period  = 0        # seconds; e.g. 2592000 = 720h = 30 days to auto-rotate
}

# Ed25519 signing key for sign/verify (Ed25519 signs the input directly; no hash_algorithm).
resource "vault_transit_secret_backend_key" "signing_key" {
  backend             = vault_mount.transit.path
  name                = "signing-key"
  type                = "ed25519"
  deletion_allowed    = false
  auto_rotate_period  = 0
}

# Derived key: every encrypt/decrypt/datakey call must carry a base64 "context".
# The per-request context is supplied by the caller, not by this resource.
# Do NOT enable convergent_encryption here: it makes equal plaintext+context produce
# equal ciphertext, which leaks equality between stored values.
resource "vault_transit_secret_backend_key" "payments" {
  backend             = vault_mount.transit.path
  name                = "payments"
  type                = "aes256-gcm96"
  derived             = true
  convergent_encryption = false
  deletion_allowed    = false
  auto_rotate_period  = 0
}

# Application policy: crypto operations with "orders" only (same as ../policies/transit-app.hcl).
resource "vault_policy" "transit_app" {
  name   = "transit-app"
  policy = <<-EOT
    # Encrypt plaintext (base64) with the orders key.
    path "transit/encrypt/orders" {
      capabilities = ["update"]
    }
    # Decrypt ciphertext produced by the orders key.
    path "transit/decrypt/orders" {
      capabilities = ["update"]
    }
    # Rewrap ciphertext under the latest key version.
    path "transit/rewrap/orders" {
      capabilities = ["update"]
    }
    # Compute an HMAC with the orders key ring.
    path "transit/hmac/orders" {
      capabilities = ["update"]
    }
    # Read key metadata only (never key material).
    path "transit/keys/orders" {
      capabilities = ["read"]
    }
  EOT
}

# Key administrator policy: lifecycle only, no encrypt/decrypt (same as ../policies/transit-key-admin.hcl).
resource "vault_policy" "transit_key_admin" {
  name   = "transit-key-admin"
  policy = <<-EOT
    # Create / read / update the orders key (delete requires deletion_allowed=true).
    path "transit/keys/orders" {
      capabilities = ["create", "read", "update", "delete"]
    }
    # Rotate the orders key.
    path "transit/keys/orders/rotate" {
      capabilities = ["update"]
    }
    # Tune the orders key: version floors, deletion_allowed, auto_rotate_period.
    path "transit/keys/orders/config" {
      capabilities = ["read", "update"]
    }
    # Create / read / update the ed25519 signing key.
    path "transit/keys/signing-key" {
      capabilities = ["create", "read", "update", "delete"]
    }
    # Rotate the signing key.
    path "transit/keys/signing-key/rotate" {
      capabilities = ["update"]
    }
    # Tune the signing key.
    path "transit/keys/signing-key/config" {
      capabilities = ["read", "update"]
    }
    # Create / read / update the derived payments key.
    path "transit/keys/payments" {
      capabilities = ["create", "read", "update", "delete"]
    }
    # Rotate the derived payments key.
    path "transit/keys/payments/rotate" {
      capabilities = ["update"]
    }
    # Tune the derived payments key.
    path "transit/keys/payments/config" {
      capabilities = ["read", "update"]
    }
    # List key names on the mount.
    path "transit/keys" {
      capabilities = ["list"]
    }
  EOT
}

output "transit_mount_path" {
  description = "Mount path of the Transit engine"
  value       = vault_mount.transit.path
}

output "transit_key_names" {
  description = "Transit keys managed by this configuration"
  value       = [vault_transit_secret_backend_key.orders.name, vault_transit_secret_backend_key.signing_key.name, vault_transit_secret_backend_key.payments.name]
}
