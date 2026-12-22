# IN-MEMORY, LOCAL DEVELOPMENT ONLY.
# Minimal Vault server configuration for trying the cert auth method locally: a TLS listener
# that accepts client certificates plus RAM-only storage. Every object disappears when the
# process exits. Never use in-memory storage or a self-signed lab CA for real secrets.
#
# 1. Generate a local CA, server certificate and client certificate first
#    (see ../examples/basic/README.md, Step 1).
# 2. Copy this file, replace every <WORK_DIR> with the directory holding server.crt/server.key.
# 3. Start Vault with:  vault server -config=<PATH_TO_THIS_FILE>
# 4. In a second shell:
#      export VAULT_ADDR="https://127.0.0.1:8200"
#      export VAULT_CACERT="<WORK_DIR>/ca.crt"
#      vault operator init -key-shares=1 -key-threshold=1
#      vault operator unseal "<UNSEAL_KEY>"
#      export VAULT_TOKEN="<ROOT_TOKEN>"

storage "inmem" {}

listener "tcp" {
  address     = "127.0.0.1:8200"
  # TLS must be enabled: client certificates travel inside the TLS handshake.
  tls_disable = false

  # Server certificate whose SAN matches how clients reach Vault (here: IP 127.0.0.1).
  tls_cert_file = "<WORK_DIR>/server.crt"
  tls_key_file  = "<WORK_DIR>/server.key"

  # Required for cert auth: ask every client for a certificate during the TLS handshake.
  # Leave tls_client_ca_file unset so the listener requests (but does not itself verify)
  # client certificates; the cert auth method decides which CAs and constraints it trusts.
  tls_disable_client_certs = false
}

# The in-memory process makes no mlock guarantees; safe to disable for local development.
disable_mlock = true
