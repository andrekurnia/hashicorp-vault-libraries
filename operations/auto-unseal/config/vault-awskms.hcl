# operations/auto-unseal/config/vault-awskms.hcl — Vault OSS node with AWS KMS auto-unseal.
# Replace every <PLACEHOLDER>. Merge the storage/listener/retry_join settings for the other
# nodes from operations/raft-ha/config/vault.hcl; the seal stanza is the only difference.
#
# The node authenticates to KMS with its AWS identity (IAM role, instance profile or ECS task
# role). No access key or secret key belongs in this file. The identity needs, on the key:
#   kms:Encrypt, kms:Decrypt, kms:DescribeKey      (see config/aws-iam-policy.json)

# ---------------------------------------------------------------------------
# seal: the root key is wrapped by this KMS key; the node unseals itself at startup.
# Every node in the cluster must use the SAME seal type and the SAME key.
# ---------------------------------------------------------------------------
seal "awskms" {
  region     = "us-east-1"
  kms_key_id = "<KMS_KEY_ID>"        # key ID, ARN, or alias/<alias-name>

  # Optional: route KMS traffic through a VPC endpoint instead of the public endpoint.
  # endpoint = "https://<KMS_VPC_ENDPOINT_HOST>"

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
