# Identity operator policy: day-to-day management of entities, entity aliases,
# internal/external groups and group aliases in the built-in identity store.
#
# `identity/` is a system backend that is present on every Vault server; there
# is no mount to enable, so this policy is the whole access-control surface.
#
# SECURITY: whoever holds this policy can attach an entity to a group that
# carries powerful policies - that is privilege escalation by design. Grant it
# only to identity operators, never to application tokens.
#
# Least privilege: scoped to the identity endpoints needed for entity/group
# administration and lookup. No policy write, no auth-mount management and no
# secret path access is granted here.

# Create or update an entity by name in the request body (POST /identity/entity).
path "identity/entity" {
  capabilities = ["create", "update"]
}

# Read, update, delete and list entities addressed by their immutable ID
# (/identity/entity/id/:id).
path "identity/entity/id/*" {
  capabilities = ["read", "update", "delete", "list"]
}

# Create/update, read, delete and list entities addressed by name
# (/identity/entity/name/:name).
path "identity/entity/name/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# Create or update an entity alias mapping an auth-method login onto an
# entity (POST /identity/entity-alias).
path "identity/entity-alias" {
  capabilities = ["create", "update"]
}

# Read, update, delete and list entity aliases by ID
# (/identity/entity-alias/id/:id).
path "identity/entity-alias/id/*" {
  capabilities = ["read", "update", "delete", "list"]
}

# Create or update an internal or external group in the request body
# (POST /identity/group).
path "identity/group" {
  capabilities = ["create", "update"]
}

# Read, update, delete and list groups by ID (/identity/group/id/:id).
path "identity/group/id/*" {
  capabilities = ["read", "update", "delete", "list"]
}

# Create/update, read, delete and list groups by name
# (/identity/group/name/:name).
path "identity/group/name/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# Create or update a group alias mapping an external group name onto a group
# (POST /identity/group-alias).
path "identity/group-alias" {
  capabilities = ["create", "update"]
}

# Read, update, delete and list group aliases by ID
# (/identity/group-alias/id/:id).
path "identity/group-alias/id/*" {
  capabilities = ["read", "update", "delete", "list"]
}

# Look up an entity by id, name or alias (POST /identity/lookup/entity).
path "identity/lookup/entity" {
  capabilities = ["create", "update"]
}

# Look up a group by id, name or alias (POST /identity/lookup/group).
path "identity/lookup/group" {
  capabilities = ["create", "update"]
}
