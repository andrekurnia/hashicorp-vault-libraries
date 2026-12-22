# config/vault-pkcs11.hcl
# Vault Enterprise server configuration with PKCS#11 auto-unseal and
# seal wrapping (Vault Enterprise Plus / HSM tier license).
#
# Every secret value is a placeholder. Supply the HSM PIN through the
# VAULT_HSM_PIN environment variable in production rather than writing it
# into this file. Never commit a real PIN, token, or key material.

ui = true

# Integrated storage (Raft). Keep snapshots of the Raft data directory and
# keep the HSM key material backed up separately; the cluster cannot unseal
# without both the storage data and the HSM keys.
storage "raft" {
  path    = "/opt/vault/data"
  node_id = "vault-hsm-1"
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_cert_file   = "/etc/vault.d/tls/vault.crt"
  tls_key_file    = "/etc/vault.d/tls/vault.key"
  tls_client_ca_file = "/etc/vault.d/tls/ca.crt"
  tls_min_version = "tls12"
}

api_addr     = "https://vault-hsm.example.com:8200"
cluster_addr = "https://vault-hsm.example.com:8201"

# Seal wrapping is enabled automatically on Vault Enterprise when a
# supporting seal (PKCS#11, or any auto-unseal seal) is configured. The
# setting below is shown ONLY as a documented way to opt out. It is a lazy
# downgrade: entries are re-written unwrapped as they are accessed, and the
# root key (and auto-unseal) stays protected regardless. Leave it unset.
# disable_sealwrap = true

# PKCS#11 auto-unseal and seal wrapping.
# On first initialization Vault stores the root key encrypted by the HSM and
# creates a separate set of recovery keys (Shamir shares) used for rekey,
# generate-root, and other recovery operations. The HSM must be reachable
# whenever the cluster starts or unseals.
seal "pkcs11" {
  # Path to the PKCS#11 provider library. Alternative: VAULT_HSM_LIB.
  lib = "/usr/vault/lib/libCryptoki2_64.so"

  # Exactly one of slot or token_label identifies the HSM partition.
  # Alternative: VAULT_HSM_SLOT or VAULT_HSM_TOKEN_LABEL.
  slot = "0"
  # token_label = "<HSM_TOKEN_LABEL>"

  # HSM user PIN. Strongly recommended to leave this out of the file and
  # export VAULT_HSM_PIN instead, or use an indirect value reference.
  pin = "<HSM_PIN>"

  # Label of the AES key Vault uses for seal wrapping. Required.
  key_label = "vault-hsm-key"

  # Label of the HMAC key Vault uses for integrity. Required.
  hmac_key_label = "vault-hsm-hmac-key"

  # Set to "true" only when the operator wants Vault to create the AES and
  # HMAC keys inside the HSM at initialization if they are not found. The
  # default ("false") expects the keys to be pre-provisioned by the HSM
  # administrator and is the safer choice for audited environments.
  generate_key = "false"

  # During a key rotation, point key_label/hmac_key_label at the NEW key and
  # pin default_key_label/default_hmac_key_label to the OLD label so existing
  # sealed entries can still be decrypted. Then run sys/sealwrap/rewrap.
  # default_key_label      = "vault-hsm-key-old"
  # default_hmac_key_label = "vault-hsm-hmac-key-old"

  # Optional performance tuning. Supported encryption mechanisms include
  # 0x1085 (CKM_AES_CBC_PAD), which requires the HMAC mechanism 0x0251.
  # mechanism      = "0x1085"
  # hmac_mechanism = "0x0251"

  # Open read/write sessions for every operation. Required by some HSMs.
  # force_rw_session = "false"

  # Concurrent HSM requests Vault may issue. Raise only if the HSM can take it.
  # max_parallel = 1
}
