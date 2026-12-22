# Database administrator policy: manage connections, dynamic roles, static roles and
# rotations. It intentionally grants NO read on database/creds/* or database/static-creds/*
# (the administrator configures access; applications consume credentials).
# Sudo/root is not required for any path below.

# List connection names under database/config.
path "database/config" {
  capabilities = ["list"]
}

# Create, read, update or delete a named connection (plugin_name, connection_url,
# allowed_roles, password_policy, root_rotation_statements).
path "database/config/*" {
  capabilities = ["create", "update", "read", "delete"]
}

# List dynamic role names under database/roles.
path "database/roles" {
  capabilities = ["list"]
}

# Create, read, update or delete a dynamic role (db_name, creation/revocation statements,
# default_ttl, max_ttl).
path "database/roles/*" {
  capabilities = ["create", "update", "read", "delete"]
}

# List static role names under database/static-roles.
path "database/static-roles" {
  capabilities = ["list"]
}

# Create, read, update or delete a static role (db_name, username, rotation_period).
path "database/static-roles/*" {
  capabilities = ["create", "update", "read", "delete"]
}

# Rotate the root credential of a connection (POST /database/rotate-root/:name).
path "database/rotate-root/*" {
  capabilities = ["update"]
}

# Force an immediate password rotation for a static role (POST /database/rotate-role/:name).
path "database/rotate-role/*" {
  capabilities = ["update"]
}

# Reset a connection's idle pool (POST /database/reset/:name) after network changes.
path "database/reset/*" {
  capabilities = ["update"]
}
