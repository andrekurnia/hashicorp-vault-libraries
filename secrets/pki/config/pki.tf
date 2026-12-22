# Internal PKI as code — Terraform (hashicorp/vault provider ~> 4.0)
# Root CA mount (pki/) -> intermediate mount (pki_int/) -> issuing role (web) -> policies.
# TTLs are explicit everywhere: root 87600h (10y), intermediate 43800h (5y),
# leaf default 24h, leaf maximum 720h (30d).
#
#   export VAULT_ADDR="<VAULT_ADDR>"
#   export VAULT_TOKEN="<TOKEN>"
#   terraform init && terraform plan && terraform apply
#
# SECURITY: the root and intermediate private keys are generated inside Vault, but Terraform
# still stores the CA certificates (and any exported key material) in its state file. Use an
# encrypted remote backend with restricted access; never commit state or plan files.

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

variable "org_name" {
  description = "Organization name used in CA common names"
  type        = string
  default     = "Example Org"
}

variable "pki_url" {
  description = "Base URL clients use to reach the intermediate mount, e.g. https://vault.example.internal:8200"
  type        = string
}

locals {
  root_ttl_seconds = 315360000 # 87600h = 10y
  int_ttl_seconds  = 157680000 # 43800h = 5y
  leaf_ttl_seconds = 86400     # 24h
  leaf_max_seconds = 2592000   # 720h = 30d
}

# ---------------------------------------------------------------------------
# Root CA mount: administrative only. Signs the intermediate CSR, nothing else.
# ---------------------------------------------------------------------------
resource "vault_mount" "pki_root" {
  path                      = "pki"
  type                      = "pki"
  description               = "Root CA (offline/administrative use only)"
  default_lease_ttl_seconds = local.root_ttl_seconds
  max_lease_ttl_seconds     = local.root_ttl_seconds
}

resource "vault_pki_secret_backend_root_cert" "root" {
  depends_on   = [vault_mount.pki_root]
  backend      = vault_mount.pki_root.path
  type         = "internal" # key never leaves Vault
  common_name  = "${var.org_name} Root CA"
  issuer_name  = "root-2026"
  ttl          = tostring(local.root_ttl_seconds)
  format       = "pem"
  key_type     = "rsa"
  key_bits     = 4096
  organization = var.org_name
}

resource "vault_pki_secret_backend_config_urls" "root" {
  backend                 = vault_mount.pki_root.path
  issuing_certificates    = ["${var.pki_url}/v1/pki/ca"]
  crl_distribution_points = ["${var.pki_url}/v1/pki/crl"]
}

# ---------------------------------------------------------------------------
# Intermediate CA mount: the only mount that issues leaf certificates.
# ---------------------------------------------------------------------------
resource "vault_mount" "pki_int" {
  path                      = "pki_int"
  type                      = "pki"
  description               = "Intermediate CA issuing short-lived internal certificates"
  default_lease_ttl_seconds = local.leaf_ttl_seconds
  max_lease_ttl_seconds     = local.int_ttl_seconds
}

resource "vault_pki_secret_backend_intermediate_cert_request" "int" {
  depends_on  = [vault_mount.pki_int]
  backend     = vault_mount.pki_int.path
  type        = "internal" # intermediate key never leaves Vault
  common_name = "${var.org_name} Intermediate Authority"
  key_type    = "rsa"
  key_bits    = 4096
}

# Signed by the root issuer named "root-2026", with an explicit TTL shorter than the root's.
resource "vault_pki_secret_backend_root_sign_intermediate" "int" {
  depends_on  = [vault_pki_secret_backend_root_cert.root]
  backend     = vault_mount.pki_root.path
  csr         = vault_pki_secret_backend_intermediate_cert_request.int.csr
  common_name = "${var.org_name} Intermediate Authority"
  issuer_ref  = "root-2026"
  ttl         = tostring(local.int_ttl_seconds)
  format      = "pem_bundle"
}

resource "vault_pki_secret_backend_intermediate_set_signed" "int" {
  backend     = vault_mount.pki_int.path
  certificate = vault_pki_secret_backend_root_sign_intermediate.int.certificate
}

# The signed intermediate becomes the mount's default issuer (addressable as "default").
resource "vault_pki_secret_backend_config_urls" "int" {
  backend                 = vault_mount.pki_int.path
  issuing_certificates    = ["${var.pki_url}/v1/pki_int/ca"]
  crl_distribution_points = ["${var.pki_url}/v1/pki_int/crl"]
  ocsp_servers            = ["${var.pki_url}/v1/pki_int/ocsp"]
}

# ---------------------------------------------------------------------------
# Issuing role: *.example.com only, EC P-256, 24h default, 30d maximum.
# ---------------------------------------------------------------------------
resource "vault_pki_secret_backend_role" "web" {
  backend                     = vault_mount.pki_int.path
  name                        = "web"
  allowed_domains             = ["example.com"]
  allow_subdomains            = true
  allow_bare_domains          = false
  allow_glob_domains          = false
  allow_wildcard_certificates = false
  allow_any_name              = false
  enforce_hostnames           = true
  allow_ip_sans               = false
  server_flag                 = true
  client_flag                 = true
  key_type                    = "ec"
  key_bits                    = 256
  ttl                         = local.leaf_ttl_seconds
  max_ttl                     = local.leaf_max_seconds
  require_cn                  = true
  no_store                    = false
}

# ---------------------------------------------------------------------------
# Policies: identical to ../policies/*.hcl, managed here for completeness.
# ---------------------------------------------------------------------------
resource "vault_policy" "pki_app_issue" {
  name   = "pki-app-issue"
  policy = <<-EOT
    # Issue a leaf certificate with the "web" role (Vault generates the key).
    path "pki_int/issue/web" {
      capabilities = ["create", "update"]
    }
    # Sign a client-generated CSR with the "web" role.
    path "pki_int/sign/web" {
      capabilities = ["create", "update"]
    }
    # Read the CA chain of the intermediate mount.
    path "pki_int/cert/ca_chain" {
      capabilities = ["read"]
    }
    # Read the CRL of the intermediate mount.
    path "pki_int/cert/crl" {
      capabilities = ["read"]
    }
  EOT
}

resource "vault_policy" "pki_root_signer" {
  name   = "pki-root-signer"
  policy = <<-EOT
    # Sign an intermediate CSR with the root issuer (break-glass only).
    path "pki/root/sign-intermediate" {
      capabilities = ["create", "update"]
    }
    # Read the root CA certificate.
    path "pki/cert/ca" {
      capabilities = ["read"]
    }
    # Read the root issuer metadata.
    path "pki/issuer/default" {
      capabilities = ["read"]
    }
  EOT
}

output "root_ca_pem" {
  description = "Root CA certificate in PEM (public; distribute to trust stores)"
  value       = vault_pki_secret_backend_root_cert.root.certificate
}

output "intermediate_issuer_ref" {
  description = "The intermediate is the default issuer of pki_int/ unless renamed; reference it as 'default'"
  value       = "default"
}
