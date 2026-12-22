# ---------------------------------------------------------------------------
# hcp-vault.tf — reference Terraform for an HCP Vault Dedicated cluster
# ---------------------------------------------------------------------------
# Provisioned separately via the HCP portal or the Terraform hcp provider.
# This file is optional reference material: the walkthrough in
# ../examples/basic/README.md assumes the cluster already exists and that you
# generated an admin token in the HCP portal.
#
# Provider credentials come from the environment (for example an HCP service
# principal's client id and secret exported as HCP_CLIENT_ID and
# HCP_CLIENT_SECRET, or an existing HCP CLI session). Never put credentials in
# this file. HCP service principals are HCP IAM identities for the HCP
# management plane — they are not Vault auth methods and cannot read Vault
# secrets.
#
# Pin the provider version your platform approves before applying.
# ---------------------------------------------------------------------------

terraform {
  required_providers {
    hcp = {
      source = "hashicorp/hcp"
    }
  }
}

provider "hcp" {
  project_id = "<HCP_PROJECT_ID>"
}

# HashiCorp Virtual Network (HVN) the Vault cluster is attached to.
resource "hcp_hvn" "vault_hvn" {
  hvn_id         = "<HVN_ID>"
  cloud_provider = "aws"
  region         = "us-west-2"
  cidr_block     = "172.25.16.0/20"
}

resource "hcp_vault_cluster" "vault" {
  cluster_id = "<HCP_VAULT_CLUSTER>"
  hvn_id     = hcp_hvn.vault_hvn.hvn_id

  # Tiers: "dev" (1 node), "standard_small" / "standard_medium" /
  # "standard_large" (3 nodes; production tiers), or the equivalent "plus_*"
  # tiers. The dev tier defaults to a public endpoint; production tiers
  # default to a private endpoint.
  tier = "dev"

  # Set explicitly to match your access pattern. A public endpoint is exposed
  # on the internet (protect it with the IP allow list below); a private
  # endpoint is reachable only through private connectivity into the HVN.
  public_endpoint = true

  # Optional IP allow list for the public endpoint: CIDR blocks, at most 50
  # entries. Only routable public addresses are valid. When the list is
  # empty, no IP restriction is applied.
  ip_allowlist {
    address     = "<ALLOWED_CIDR>"
    description = "Operator workstation egress range"
  }

  # Prevent accidental cluster deletion. Remove this block (and apply) before
  # you really intend to destroy the cluster.
  lifecycle {
    prevent_destroy = true
  }
}

# The public endpoint URL is empty when public_endpoint is false.
output "vault_public_endpoint_url" {
  description = "Public Vault endpoint; usable as VAULT_ADDR when the public endpoint is enabled."
  value       = hcp_vault_cluster.vault.vault_public_endpoint_url
}

output "vault_private_endpoint_url" {
  description = "Private Vault endpoint; reachable through private connectivity into the HVN."
  value       = hcp_vault_cluster.vault.vault_private_endpoint_url
}
