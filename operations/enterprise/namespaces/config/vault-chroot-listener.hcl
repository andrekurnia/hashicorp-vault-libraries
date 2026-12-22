# config/vault-chroot-listener.hcl
# Vault Enterprise namespace chroot listener example (Vault Enterprise 1.15+).
#
# The default listener on 8200 serves the root namespace, so clients must send
# a namespace with VAULT_NAMESPACE, -namespace, or the X-Vault-Namespace header.
# The second listener on 8300 sets chroot_namespace = "tenant-a": every request
# arriving on 8300 is resolved inside tenant-a. A client connecting there cannot
# address another namespace, even if it sends a namespace header.
#
# This file is a configuration snippet; merge it into your vault.hcl and
# replace all placeholder paths and addresses. It is not applied by anything in
# this repository.

ui = true

storage "raft" {
  path    = "/vault/data"
  node_id = "vault-node-1"
}

api_addr     = "https://vault.example.com:8200"
cluster_addr = "https://vault.example.com:8201"

# Default listener: root namespace, all namespaces addressable via headers.
listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "/etc/vault.d/tls/vault.crt"
  tls_key_file  = "/etc/vault.d/tls/vault.key"
}

# Chroot listener: pinned to tenant-a. Use a certificate whose SAN matches the
# hostname tenant applications dial (for example tenant-a.vault.example.com).
listener "tcp" {
  address          = "0.0.0.0:8300"
  chroot_namespace = "tenant-a"
  tls_cert_file    = "/etc/vault.d/tls/tenant-a.crt"
  tls_key_file     = "/etc/vault.d/tls/tenant-a.key"
}
