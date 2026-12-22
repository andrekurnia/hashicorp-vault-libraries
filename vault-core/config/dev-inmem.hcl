# IN-MEMORY, LOCAL DEVELOPMENT ONLY.
# Starts a single Vault process with storage that lives in RAM: every secret, policy and
# token is lost when the process exits. Never use this configuration for real secrets.
#
#   vault server -config=vault-core/config/dev-inmem.hcl
#
# Then, in another shell, initialise it (1 key share is fine for a throwaway instance):
#   export VAULT_ADDR="http://127.0.0.1:8200"
#   vault operator init -key-shares=1 -key-threshold=1
#   vault operator unseal <UNSEAL_KEY>
#   export VAULT_TOKEN="<ROOT_TOKEN>"

storage "inmem" {}

listener "tcp" {
  address     = "127.0.0.1:8200"
  # TLS is disabled ONLY because this listener binds to loopback for local development.
  tls_disable = true
}

# The in-memory dev process makes no mlock guarantees; safe to disable here.
disable_mlock = true

ui = true
