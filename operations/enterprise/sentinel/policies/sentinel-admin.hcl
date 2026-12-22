# policies/sentinel-admin.hcl
# Vault Enterprise Sentinel operator ACL policy: manage Endpoint Governing
# Policies (EGP) and Role Governing Policies (RGP) without granting access to
# any secrets.
#
# Write it as an operator and bind it to a short-lived token:
#   vault policy write sentinel-admin sentinel-admin.hcl
#   vault token create -policy=sentinel-admin -ttl=1h -renewable=false
#
# ACL policies and Sentinel policies live in separate namespaces of names: an
# RGP cannot share a name with an ACL policy.

# Create, read, update, and delete EGP policies by name.
path "sys/policies/egp/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List EGP policies and the paths each one is attached to.
path "sys/policies/egp" {
  capabilities = ["list"]
}

# Create, read, update, and delete RGP policies by name.
path "sys/policies/rgp/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# List RGP policies.
path "sys/policies/rgp" {
  capabilities = ["list"]
}

# Probe the token's own effective capabilities (vault token capabilities).
path "sys/capabilities-self" {
  capabilities = ["update"]
}

# Look up the operator token's own metadata and TTL.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Renew the operator token before its short TTL expires.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
