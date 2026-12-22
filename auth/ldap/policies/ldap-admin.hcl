# LDAP mapping-admin policy: manage the Vault-side mappings that turn directory group names
# and usernames into Vault policies. This is a privileged role: whoever can attach a policy
# to a directory group can grant that policy to anyone in the group.
#
# Least privilege: this policy covers ONLY auth/ldap/groups and auth/ldap/users (create,
# read, update, delete and list for the mappings). It deliberately does NOT grant access to
# auth/ldap/config (which holds the bind credentials), does not grant auth/ldap/login, and
# does not grant policy management or secret access.

# LDAP group mappings collection: list the mapped group names (vault list auth/ldap/groups).
path "auth/ldap/groups" {
  capabilities = ["list"]
}

# LDAP group mappings: create/read/update/delete a mapping such as vault-readonly -> ldap-readonly-app.
path "auth/ldap/groups/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# LDAP user mappings collection: list the mapped usernames (vault list auth/ldap/users).
path "auth/ldap/users" {
  capabilities = ["list"]
}

# LDAP user mappings: create/read/update/delete a mapping such as alice -> groups=vault-readonly.
path "auth/ldap/users/*" {
  capabilities = ["create", "read", "update", "delete"]
}
