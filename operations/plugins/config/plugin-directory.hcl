# plugins/config/plugin-directory.hcl
#
# Server configuration snippet for external plugins. Merge these settings into
# /etc/vault/vault.hcl on every node and restart the Vault service: the plugin
# directory is read once at startup.
#
# Filesystem layout expected next to these settings:
#   /opt/vault/plugins              root:vault 0750 (no write access for "vault")
#   /opt/vault/plugins/<plugin-name> root:vault 0750 (binary)
#
# Do not name plugin binaries in configuration: the catalog entry
# (sys/plugins/catalog/<type>/<name>) is where a binary is registered with its
# SHA-256 checksum. Vault resolves <plugin-name> to <plugin_directory>/<name>.

plugin_directory = "/opt/vault/plugins"

# Keep memory locking enabled (false is the default). Vault launches external
# plugins as child processes and expects locked memory; the systemd unit must
# grant CAP_IPC_LOCK and LimitMEMLOCK=infinity. A hardened unit that does this
# is maintained in ../hardening/config/vault.service.
disable_mlock = false

# The listeners, storage and API addresses live in the node's main server
# configuration. A complete hardened example is in
# ../hardening/config/vault-hardened.hcl.
