# Database — basic runnable walkthrough

Ordered walkthrough for the database secrets engine against **PostgreSQL**: bootstrap the Vault
root user, mount and tune the engine, create a password policy, configure the connection,
rotate the root password, create a dynamic role (`1h` default / `24h` max TTL) and a static
role (`24h` rotation), read both credential types, exercise the lease lifecycle, then apply the
policies from [`../../policies/`](../../policies/) and test them with a scoped token.

> **Environment:** the Vault side runs against a **fresh `vault server -dev` — in-memory, local
> development only** (all Vault state vanishes when the process stops). **A real database is
> required:** unlike KV, PKI or Transit, the database engine connects to an external server.
> This walkthrough needs a reachable PostgreSQL 13+ server with TLS (`sslmode=require`) and an
> admin login for the one-time bootstrap. MySQL 8 / MariaDB and SQL Server work the same way —
> swap the plugin name, DSN and statements from [`../../config/mysql-connection.json`](../../config/mysql-connection.json),
> [`../../config/mysql-role.json`](../../config/mysql-role.json),
> [`../../config/mssql-connection.json`](../../config/mssql-connection.json) and
> [`../../config/mssql-role.json`](../../config/mssql-role.json).

## 0. One-time database bootstrap (run as a DB admin)

```bash
# Edit config/postgres-setup.sql and replace <PLACEHOLDER> values first.
# It creates: vault_admin (LOGIN CREATEROLE) and app_static (existing app user).
psql "postgresql://<DB_ADMIN>@<DB_HOST>:5432/<DB_NAME>?sslmode=require" -f config/postgres-setup.sql
```

Then start the Vault lab server. Terminal A:

```bash
# In-memory, local development only: Vault data is discarded when this process exits.
vault server -dev -dev-root-token-id="<DEV_ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

Terminal B:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"   # the local dev server only
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
vault status                                 # initialized, unsealed, version 1.15+
cd secrets/database                          # run the remaining commands from this folder
```

## 1. Mount the engine, tune TTLs, create the password policy

```bash
vault secrets enable database
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h database/

# Password policy used for root rotation and generated passwords (24 chars, 4 charsets).
vault write sys/policies/password/db-passwords policy=@config/password-policy.hcl
vault read sys/policies/password/db-passwords | grep -E '^(length|policy)\b' || true
```

## 2. Configure the connection to PostgreSQL

```bash
vault write database/config/postgres \
  plugin_name="postgresql-database-plugin" \
  allowed_roles="app-readonly,app-static" \
  connection_url="postgresql://{{username}}:{{password}}@<DB_HOST>:5432/<DB_NAME>?sslmode=require" \
  username="<VAULT_DB_USER>" \
  password="<DB_PASSWORD>" \
  password_policy="db-passwords" \
  verify_connection=true

# API equivalent (replace the placeholders in config/postgres-connection.json first):
#   curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST \
#     -d @config/postgres-connection.json "$VAULT_ADDR/v1/database/config/postgres"

vault read database/config/postgres | grep -E '^(plugin_name|allowed_roles)\b'
```

`verify_connection=true` makes this write fail fast if Vault cannot reach the database or the
root credentials are wrong. `<VAULT_DB_USER>` must be `vault_admin` (or whatever you created
in step 0) and `<DB_PASSWORD>` the `<VAULT_DB_PASSWORD>` you put in the SQL file.

## 3. Rotate the root password so only Vault knows it

```bash
vault write -f database/rotate-root/postgres

# The password is now unknown to you; Vault still manages users through the connection:
vault read database/config/postgres | grep -E '^(plugin_name|allowed_roles)\b'
```

From this point the `vault_admin` password in `postgres-setup.sql` no longer works.

## 4. Dynamic role `app-readonly` (1h default, 24h max, SELECT only)

```bash
# JSON body with creation/revocation/rollback/renew statements and TTLs:
vault write database/roles/app-readonly @config/postgres-role.json

vault read database/roles/app-readonly | grep -E '^(db_name|default_ttl|max_ttl|credential_type)\b'
```

## 5. Static role `app-static` (existing user, 24h rotation)

```bash
# Vault rotates app_static's password immediately on creation, then every 24h.
vault write database/static-roles/app-static \
  db_name="postgres" username="<STATIC_APP_USER>" rotation_period="24h"

vault read database/static-roles/app-static | grep -E '^(db_name|username|rotation_period)\b'
```

## 6. Read dynamic credentials and use them

```bash
vault read database/creds/app-readonly          # username, password, lease_id, lease_duration=3600

# In an application, read the JSON response and use the fields directly (do not echo them):
CREDS="$(vault read -format=json database/creds/app-readonly)"
DB_USER="$(echo "$CREDS" | jq -r .data.username)"
DB_PASS="$(echo "$CREDS" | jq -r .data.password)"
LEASE_ID="$(echo "$CREDS" | jq -r .lease_id)"

# Prove the dynamic user exists and is SELECT-only:
PGPASSWORD="$DB_PASS" psql "postgresql://${DB_USER}@<DB_HOST>:5432/<DB_NAME>?sslmode=require" \
  -c "SELECT current_user;" -c "CREATE TABLE should_fail (id int);" || echo "CREATE denied as expected"
```

## 7. Lease lifecycle: renew, revoke, revoke by prefix

```bash
# Renew the lease (up to the role's max_ttl of 24h).
vault lease renew "$LEASE_ID"

# Revoke it now: Vault runs revocation_statements (DROP ROLE IF EXISTS ...).
vault lease revoke "$LEASE_ID"

# The credential no longer works:
PGPASSWORD="$DB_PASS" psql "postgresql://${DB_USER}@<DB_HOST>:5432/<DB_NAME>?sslmode=require" \
  -c "SELECT 1;" || echo "revoked credential rejected as expected"

# Revoke every outstanding credential of the role in one call (incident stop button).
vault lease revoke -prefix database/creds/app-readonly
```

## 8. Static credentials and forced rotation

```bash
vault read database/static-creds/app-static     # username, password, rotation_period, last_vault_rotation, ttl

# Force a rotation right now; the previous password becomes invalid.
vault write -f database/rotate-role/app-static
vault read database/static-creds/app-static     # same username, new password, ttl reset

# Confirm the rotated password works (read into a variable, do not echo it):
STATIC_PASS="$(vault read -format=json database/static-creds/app-static | jq -r .data.password)"
PGPASSWORD="$STATIC_PASS" psql "postgresql://<STATIC_APP_USER>@<DB_HOST>:5432/<DB_NAME>?sslmode=require" \
  -c "SELECT current_user;"
```

## 9. Apply the policies and test with a scoped token

```bash
vault policy write db-app-readonly policies/db-app-readonly.hcl
vault policy write db-app-static   policies/db-app-static.hcl
vault policy write db-admin        policies/db-admin.hcl

vault token create -policy=db-app-readonly -ttl=15m -display-name=db-app -field=token > /tmp/db-app.token
export DB_TOKEN="$(cat /tmp/db-app.token)"

# Allowed: read dynamic credentials for app-readonly (each read creates a new user + lease).
VAULT_TOKEN="$DB_TOKEN" vault read -field=username database/creds/app-readonly
VAULT_TOKEN="$DB_TOKEN" vault token capabilities database/creds/app-readonly   # [read]
# Denied: other roles, static creds, role/config management.
VAULT_TOKEN="$DB_TOKEN" vault token capabilities database/creds/other-role     # [deny]
VAULT_TOKEN="$DB_TOKEN" vault token capabilities database/static-creds/app-static  # [deny]
VAULT_TOKEN="$DB_TOKEN" vault read database/roles/app-readonly                 # denied
```

## 10. Verify, rotate and tear down

```bash
bash verify.sh                      # read-only: mount, roles, connection metadata, capabilities
```

- Root rotation, static rotation, lease/token revocation, removing roles/connection/mount:
  [`../../rotate-revoke.md`](../../rotate-revoke.md)
- Read-only checks for the finished lab: [`../../verify.sh`](../../verify.sh)

## Optional: Terraform equivalent

[`../../config/terraform.tf`](../../config/terraform.tf) manages the mount
(`default_lease_ttl_seconds=3600`, `max_lease_ttl_seconds=86400`), the password policy, the
`postgres` connection, the dynamic role `app-readonly` (`default_ttl=3600`, `max_ttl=86400`),
the static role `app-static` (`rotation_period=86400`) and the application policies.

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
export TF_VAR_vault_addr="$VAULT_ADDR"
export TF_VAR_db_host="<DB_HOST>"
export TF_VAR_db_name="<DB_NAME>"
export TF_VAR_db_user="<VAULT_DB_USER>"
export TF_VAR_db_password="<DB_PASSWORD>"
terraform init && terraform apply
# then rotate the root password so the password in state is no longer valid:
vault write -f database/rotate-root/postgres
```

## What just happened

1. **Connection config** — Vault connected to PostgreSQL as `vault_admin` (verified), then
   `rotate-root` replaced that password with one generated from `db-passwords`; only Vault
   knows it now.
2. **Dynamic role** — `database/creds/app-readonly` ran the creation statements, creating a
   fresh `v-...` role with `LOGIN`, a random password and `VALID UNTIL`, granted `SELECT`, and
   returned it in a lease (`lease_duration=3600`, renewable up to `max_ttl=86400`).
3. **Lease revocation** — `vault lease revoke` ran `DROP ROLE IF EXISTS` immediately, so the
   credential stopped working before its TTL expired; `-prefix` revoked all leases of the role.
4. **Static role** — `app_static` already existed; Vault rotated its password at role creation
   and again on `rotate-role` (`rotation_period=24h`), and `database/static-creds` returned the
   current one. The old password died at rotation.
5. **Policies** — the scoped token could only read `database/creds/app-readonly`; the static
   creds, other roles, role definitions and the connection were all denied. `db-admin` manages
   configuration without ever receiving credentials.
6. **Nothing secret was printed by design** — credentials were read into shell variables; the
   read-only `verify.sh` never touches the credential endpoints.
