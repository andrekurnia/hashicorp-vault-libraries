# Templated self-service policy: each entity may read its own identity record
# and read/write only its own KV v2 space under secret/users/<entity-id>/.
#
# {{identity.entity.id}} is substituted at request time with the caller's entity
# ID, so one policy file serves every entity and no two entities share a path.
# A token that is not linked to an entity (no alias mapped to an entity) cannot
# resolve the template and is denied - the safe failure mode.
#
# The template uses the immutable, server-assigned entity ID. Do not template on
# metadata or names that an entity could change itself.
#
# Least privilege: read-only on identity (no entity/group update, so a user
# cannot promote themselves), and create/read/update/delete on its own KV v2
# prefix only.

# Read the caller's own entity record (metadata and group memberships).
path "identity/entity/id/{{identity.entity.id}}" {
  capabilities = ["read"]
}

# Read, write and delete values in the caller's own KV v2 space only.
path "secret/data/users/{{identity.entity.id}}/*" {
  capabilities = ["create", "read", "update", "delete"]
}

# Read metadata and list keys in the caller's own KV v2 space only.
path "secret/metadata/users/{{identity.entity.id}}/*" {
  capabilities = ["read", "list"]
}
