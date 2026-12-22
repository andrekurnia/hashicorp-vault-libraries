# plugins/policies/plugin-admin.hcl
#
# Least-privilege operator policy for the external plugin catalog.
# It allows a plugin operator to list, register, inspect, deregister and reload
# plugins, and nothing else: no access to secrets, policies, auth methods or
# unseal/rekey operations. Use it only through a short-lived token.
#
# Version assumption: Vault OSS 1.15+. Listing catalog entries is not
# sudo-protected; register, read (info) and delete are root-protected and
# require sudo in addition to the path capability.

# List every plugin type (GET/LIST sys/plugins/catalog).
path "sys/plugins/catalog" {
  capabilities = ["list"]
}

# List catalog entries of one type (LIST sys/plugins/catalog/<type>) and manage
# individual entries (POST/GET/DELETE sys/plugins/catalog/<type>/<name>).
# Vault's register, read and delete endpoints are root-protected and require
# sudo in addition to the path capability, so sudo is granted for them here.
path "sys/plugins/catalog/*" {
  capabilities = ["create", "read", "update", "delete", "list", "sudo"]
}

# Reload mounted plugin processes after registering a new version
# (PUT sys/plugins/reload/backend) and read the reload status. Reload is a
# root-protected operator action, so Vault requires sudo alongside update.
path "sys/plugins/reload/*" {
  capabilities = ["read", "update", "sudo"]
}
