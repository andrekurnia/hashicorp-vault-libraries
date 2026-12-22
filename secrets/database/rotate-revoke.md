# Database — rotation and revocation runbook

How to rotate the credentials the database engine manages (Vault's root password, static-role
passwords), revoke issued credentials and tokens, and remove roles, the connection, the mount
and the policies — with a verification step after each stage. Replace every `<PLACEHOLDER>` and
work against a dev server (**in-memory, local development only**) or an approved environment.

```bash
export VAULT_ADDR="<VAULT_ADDR>"
export VAULT_TOKEN="<TOKEN>"
```

## 1. Rotate the connection's root password

Vault generates the new password from the connection's `password_policy` (here `db-passwords`),
updates the database account using `root_rotation_statements`, and stores the new value
internally. After this call the previous root password is invalid and the new one is **never
returned**.

```bash
vault write -f database/rotate-root/postgres

# Schedule it too: rotate automatically every 30 days (768h).
vault write database/config/postgres \
  plugin_name="postgresql-database-plugin" \
  allowed_roles="app-readonly,app-static" \
  connection_url="postgresql://{{username}}:{{password}}@<DB_HOST>:5432/<DB_NAME>?sslmode=require" \
  username="<VAULT_DB_USER>" \
  password_policy="db-passwords" \
  verify_connection=true \
  rotation_period="768h"

# Verify: connection metadata only (no password is returned by a read).
vault read database/config/postgres | grep -E '^(plugin_name|allowed_roles|rotation_period)\b'
```

Do not reuse the original bootstrap password afterwards; treat it as burned. The documented
default rotation statement for the PostgreSQL plugin is
`ALTER ROLE "{{username}}" WITH PASSWORD '{{password}}';` — if your `vault_admin` login is
managed differently, set `root_rotation_statements` explicitly.

## 2. Rotate static-role passwords

```bash
# Rotate now: the old app_static password stops working immediately.
vault write -f database/rotate-role/app-static

# Confirm the rotation happened without printing the password.
vault read database/static-creds/app-static | grep -E '^(username|rotation_period|last_vault_rotation|ttl)\b'
```

On-demand rotation is for incidents (suspected leak, staff departure). Routine rotation is
already scheduled by `rotation_period="24h"` on the role, or by a cron `rotation_schedule`
(UTC) with an optional `rotation_window` (minimum `1h`). To move from a fixed period to a
schedule, rewrite the role:

```bash
vault write database/static-roles/app-static \
  db_name="postgres" username="<STATIC_APP_USER>" \
  rotation_schedule="0 3 * * *" rotation_window="2h"
```

## 3. Revoke leases (dynamic credentials)

Every `database/creds/<role>` read creates a lease; revoking the lease runs the role's
`revocation_statements` (`DROP ROLE IF EXISTS ...` / `DROP USER ...`) so the login disappears
from the database at once.

```bash
# One lease: find the lease ID without reading credentials.
vault list -format=json sys/leases/lookup/database/creds/app-readonly

# Revoke one lease by ID.
vault lease revoke "database/creds/app-readonly/<LEASE_SUFFIX>"

# Incident stop button: revoke every lease issued for the role.
vault lease revoke -prefix database/creds/app-readonly

# Verify no leases remain for the role.
vault list sys/leases/lookup/database/creds/app-readonly 2>&1 || true
```

Revoking only the token does **not** drop the dynamic database users: their leases outlive the
token that requested them unless you revoke the leases (or the token's leases with
`vault token revoke -mode=orphan` on an orphan token). Always do step 3 after a credential
leak. `vault write database/reset/postgres` closes idle pooled connections when a database
connection is suspected stale.

## 4. Revoke tokens

```bash
# Revoke a specific application token (use the token value or its accessor).
vault token revoke "$DB_TOKEN"
vault token revoke -accessor "<TOKEN_ACCESSOR>"

# Revoke every token carrying a policy (e.g. after a policy change or a leak).
vault token revoke -mode=accessor -policy=db-app-readonly
```

List tokens to find accessors: `vault list -format=json auth/token/accessors` (offline/root
only). Check the revocation: `vault token lookup "$DB_TOKEN"` must fail.

## 5. Remove roles, the connection, the mount and the policies

```bash
# Remove the roles first (no new leases can be issued), then drain existing leases.
vault delete database/static-roles/app-static
vault delete database/roles/app-readonly
vault lease revoke -prefix database/creds/app-readonly

# Remove the connection. The database user Vault was using (vault_admin) still exists;
# drop it with your DB admin credentials if the connection is being retired for good.
vault delete database/config/postgres

# Disable the engine: removes all remaining configuration under database/.
vault secrets disable database/

# Remove the policies.
vault policy delete db-app-readonly
vault policy delete db-app-static
vault policy delete db-admin
```

The generated passwords themselves are not individually deletable — revoking the lease drops the
dynamic users, rotating removes the previous static password, and disabling the mount discards
the stored root password.

## 6. Verification of removal

```bash
# Engine gone?
vault secrets list -format=json | grep -q '"database/"' && echo "STILL PRESENT" || echo "database/ disabled"

# Policies gone?
vault policy list | grep -E '^(db-app-readonly|db-app-static|db-admin)$' || echo "policies removed"

# Leases gone for the role prefix (should list nothing / report no leases)?
vault list sys/leases/lookup/database/creds/app-readonly 2>&1 || true

# Static role lease gone?
vault list sys/leases/lookup/database/static-creds/app-static 2>&1 || true
```

On the database side, confirm the dynamic users were dropped:

```sql
-- PostgreSQL: should return only vault_admin and app_static (no v-... users left).
SELECT rolname FROM pg_roles WHERE rolname LIKE 'v-%' OR rolname IN ('vault_admin', 'app_static');
```

If the mount was already disabled before revoking leases, the dynamic users were left behind in
the database — delete any remaining `v-...` accounts with your DB admin credentials.

## 7. Dev-server cleanup

```bash
rm -f /tmp/db-app.token
unset DB_TOKEN VAULT_TOKEN
# Stop the `vault server -dev` process (Ctrl+C) — its in-memory state is discarded.
```

For the read-only health check of a running lab, see [`verify.sh`](verify.sh). Step-by-step
usage is in [`examples/basic/README.md`](examples/basic/README.md).
