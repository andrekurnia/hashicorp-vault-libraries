# operations/auto-unseal/config/vault-azurekeyvault.hcl — Vault OSS node with Azure Key Vault
# auto-unseal. Replace every <PLACEHOLDER>.
#
# Preferred authentication: a managed identity attached to the Azure VM or VM scale set that
# runs Vault. With a system-assigned managed identity, OMIT client_id and client_secret; Vault
# picks up the identity (MSI) automatically. The identity must be allowed to wrap and unwrap
# with the key in the Key Vault.
#
# Only if a service principal must be used instead, reference the secret indirectly so it never
# sits in this file (indirect value references: file:// or env://):
#   client_id     = "<AZURE_CLIENT_ID>"
#   client_secret = "file:///etc/vault.d/azure-client-secret"

# ---------------------------------------------------------------------------
# seal: the root key is wrapped by this Azure Key Vault key; the node unseals itself at startup.
# Every node in the cluster must use the SAME seal type, vault_name and key_name.
# ---------------------------------------------------------------------------
seal "azurekeyvault" {
  tenant_id  = "<AZURE_TENANT_ID>"
  vault_name = "<KEY_VAULT_NAME>"
  key_name   = "<KEY_NAME>"

  # environment = "AZUREPUBLICCLOUD"     # default; change for sovereign clouds

  # Optional, only when auto-unseal to auto-unseal migration is in progress:
  # disabled = true
}

# ---------------------------------------------------------------------------
# storage: integrated Raft (single node or HA). node_id is unique per node.
# ---------------------------------------------------------------------------
storage "raft" {
  path    = "/vault/data"
  node_id = "<NODE_ID>"
}

# ---------------------------------------------------------------------------
# listener: :8200 API/UI, :8201 Raft cluster port. TLS is mandatory in production.
# ---------------------------------------------------------------------------
listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/etc/vault/tls/vault.crt"
  tls_key_file    = "/etc/vault/tls/vault.key"
  tls_min_version = "tls12"
}

api_addr      = "https://<NODE_HOSTNAME>:8200"
cluster_addr  = "https://<NODE_HOSTNAME>:8201"
disable_mlock = false
ui            = true
log_level     = "info"
log_format    = "standard"
