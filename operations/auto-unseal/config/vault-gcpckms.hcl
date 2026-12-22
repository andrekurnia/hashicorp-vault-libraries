# operations/auto-unseal/config/vault-gcpckms.hcl — Vault OSS node with GCP Cloud KMS
# auto-unseal. Replace every <PLACEHOLDER>.
#
# Preferred authentication: the service account attached to the GCE instance / GKE node pool,
# resolved through application default credentials. When that is in place, OMIT the credentials
# parameter entirely (or set GOOGLE_APPLICATION_CREDENTIALS in the service environment).
# The service account needs, on the crypto key:
#   cloudkms.cryptoKeyVersions.useToEncrypt
#   cloudkms.cryptoKeyVersions.useToDecrypt
#   cloudkms.cryptoKeys.get
# which the provider documents as roles/cloudkms.cryptoKeyEncrypterDecrypter.

# ---------------------------------------------------------------------------
# seal: the root key is wrapped by this Cloud KMS key; the node unseals itself at startup.
# Every node in the cluster must use the SAME seal type, key_ring and crypto_key.
# Keep old key versions enabled: Vault data wrapped by them must stay decryptable.
# ---------------------------------------------------------------------------
seal "gcpckms" {
  project    = "<GCP_PROJECT_ID>"
  region     = "global"
  key_ring   = "<KEY_RING_NAME>"
  crypto_key = "<CRYPTO_KEY_NAME>"

  # Only if the node has no attached service account: path to a service account key JSON.
  # Prefer workload identity or the attached service account over a key file on disk.
  # credentials = "/etc/vault.d/gcp-credentials.json"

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
