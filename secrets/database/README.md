# Database — dynamic, short-lived credentials and managed static passwords

`secrets/database/` covers Vault's database secrets engine: connection configs for the
PostgreSQL, MySQL/MariaDB and MSSQL plugins, **dynamic roles** that create a fresh database
user per lease, **static roles** that rotate the password of an existing user on a schedule,
**root credential rotation**, the statements that create and drop users, and the least-privilege
policy split between applications and database administrators.

- **Edition:** Vault Community Edition (OSS). No Enterprise features are required.
- **Minimum Vault version:** 1.15+ for every command shown. Dynamic + static roles and root
  credential rotation for all built-in plugins exist since Vault 1.6; `password_policy` on a
  connection since 1.5; `disable_escaping` for MSSQL since 1.10; `credential_config`
  (`password_policy` per role) since 1.11.
- **Policies:** [`policies/`](policies/) · **Walkthrough:** [`examples/basic/README.md`](examples/basic/README.md)
- **Config payloads:** [`config/`](config/) · **Verify:** [`verify.sh`](verify.sh) · **Rotate/revoke:** [`rotate-revoke.md`](rotate-revoke.md)

## What it is

The database engine turns Vault into a **credential broker for databases**. You register a
connection (plugin + connection URL + a privileged "root" database user only Vault knows), then
define roles that tell Vault what to do:

- **Dynamic role** — on every `vault read database/creds/<role>`, Vault runs the role's
  `creation_statements` to `CREATE USER/ROLE` with a random password, and returns `username` +
  `password` in a **lease** (here `default_ttl="1h"`, `max_ttl="24h"`). When the lease expires
  or is revoked, Vault runs `revocation_statements` to `DROP` the user. Credentials exist only
  as long as the lease.
- **Static role** — Vault takes over an **existing** database user (e.g. a legacy app account
  that cannot be replaced) and rotates its password on `rotation_period` (here `24h`) or on a
  cron `rotation_schedule`. `vault read database/static-creds/<role>` returns the current
  password; it stays valid until Vault's next rotation (and until `ttl` counts down).
- **Root credential rotation** — `vault write -f database/rotate-root/<conn>` replaces the
  connection's root password. After that, only Vault knows it.

Supported plugins in this folder: `postgresql-database-plugin`, `mysql-database-plugin`,
`mssql-database-plugin`. Other built-in plugins (Oracle, MongoDB, Snowflake, Redis, ...) follow
the same config/role model.

## When to use it / When NOT to use it

**Use the database engine for**

- Application database credentials of any kind: web servers, batch jobs, CI pipelines,
  operators doing break-glass access.
- Replacing shared, long-lived DB passwords with per-instance, short-lived users.
- Legacy accounts that cannot be removed: adopt them as **static roles** so Vault keeps their
  password rotated.
- Removing the root/admin DB password from config files, Helm charts and CI secrets: Vault
  holds it and rotates it.

**Do NOT use it for**

- **Storing application config or API keys** — that is [`secrets/kv/`](../kv/README.md)
  (prefer dynamic engines over static values wherever possible).
- **Making the root credential an application credential.** The connection's root user must
  only be used by Vault; never hand it to an app or add it to a static role.
- **Schema migrations, DDL or admin SQL** — dynamic users get only the privileges you put in
  `creation_statements` (SELECT in the examples). Keep it that way.
- **Databases the Vault server cannot reach** — Vault opens the connection itself; network,
  TLS and firewall rules between Vault and the database are prerequisites.
- **MongoDB Atlas root rotation** — not supported by that plugin's root rotation; every other
  built-in plugin supports rotate-root.

## How it works

```
   [one-time setup]  admin creates DB user vault_admin (CREATEROLE)   ──► config/postgres-setup.sql
        │
        ▼
   POST database/config/postgres  { plugin_name, connection_url, username, password }
        │                         Vault connects as the root user; root password is now in Vault
        ▼
   POST database/rotate-root/postgres   ──► Vault replaces the root password; nobody else knows it
        │
        ├── dynamic role  database/roles/app-readonly  (default_ttl 1h, max_ttl 24h)
        │      vault read database/creds/app-readonly
        │        ──► Vault runs creation_statements: CREATE ROLE "v-token-..." ... GRANT SELECT ...
        │        ──► response: username, password, lease_id, lease_duration=3600, renewable=true
        │      lease renew  ──► extends up to max_ttl (24h)
        │      lease revoke ──► Vault runs revocation_statements: DROP ROLE IF EXISTS ...
        │
        └── static role   database/static-roles/app-static  (username app_static, rotation_period 24h)
               vault read database/static-creds/app-static
                 ──► response: username, password, rotation_period, last_vault_rotation, ttl
               vault write -f database/rotate-role/app-static   ──► force rotation now
```

**Connection configs** (`database/config/<name>`):

| Field | Meaning |
|---|---|
| `plugin_name` | `postgresql-database-plugin`, `mysql-database-plugin`, `mssql-database-plugin` |
| `connection_url` | Templated DSN using `{{username}}` and `{{password}}`; required for root rotation |
| `username` / `password` | Initial root credentials (Vault substitutes them into `connection_url`) |
| `allowed_roles` | Roles permitted to use this connection (list of role names; never `"*"`) |
| `password_policy` | Password policy applied to generated passwords (root rotation + roles without their own) |
| `root_rotation_statements` | SQL used by `rotate-root` (plugin default is used when omitted) |
| `verify_connection` | Connect check on create (default `true`) |
| `disable_escaping` | Do not escape special characters in username/password (needed for MSSQL ADO strings, Vault 1.10+) |

Connection URLs by plugin (see [`config/`](config/)):

- **PostgreSQL:** `postgresql://{{username}}:{{password}}@<DB_HOST>:5432/<DB_NAME>?sslmode=require`
- **MySQL/MariaDB:** `{{username}}:{{password}}@tcp(<DB_HOST>:3306)/` (a Go MySQL DSN, **not**
  `mysql://...`)
- **MSSQL:** `sqlserver://{{username}}:{{password}}@<DB_HOST>:1433` or the ADO form
  `server=<DB_HOST>;port=1433;user id={{username}};password={{password}};database=<DB_NAME>;`
  with `disable_escaping=true`. Note the ADO form contains a `user id`/`password` pair.

**Roles** (`database/roles/<name>` for dynamic, `database/static-roles/<name>` for static):

| Field | Meaning |
|---|---|
| `db_name` | Connection name the role uses |
| `creation_statements` | SQL run on `database/creds/<role>` (`{{name}}`, `{{password}}`, `{{expiration}}`) |
| `revocation_statements` | SQL run on lease expiry/revocation (`{{name}}`). If omitted, a generic drop-user statement is used — always write it explicitly |
| `rollback_statements` | SQL run if creation fails halfway (PostgreSQL supported) |
| `renew_statements` | SQL run on lease renew (PostgreSQL supported; renews `VALID UNTIL`) |
| `default_ttl` / `max_ttl` | Lease TTL bounds for dynamic credentials (here `1h` / `24h`) |
| `credential_type` / `credential_config` | `password` for these three plugins; `rsa_private_key` / `client_certificate` are plugin-specific and not supported by PostgreSQL/MySQL/MSSQL |
| `username` (static) | Existing database user the static role owns |
| `rotation_period` (static) | How often Vault rotates the password, minimum 5 seconds; mutually exclusive with `rotation_schedule` |

**Why explicit revocation statements matter.** PostgreSQL's `DROP ROLE` is the generic default;
MySQL should drop the full `'{{name}}'@'%'` account; MSSQL creation makes a **server-level login
plus a database user**, so revocation must drop both or orphaned logins accumulate. See
[`config/postgres-role.json`](config/postgres-role.json), [`config/mysql-role.json`](config/mysql-role.json)
and [`config/mssql-role.json`](config/mssql-role.json).

**Leases and TTLs.** The mount is tuned with explicit TTLs
(`vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h database/`). Each role then sets
`default_ttl="1h"` and `max_ttl="24h"`. `vault lease renew "<LEASE_ID>"` extends a dynamic
credential lease (and runs `renew_statements` where supported) up to `max_ttl`;
`vault lease revoke "<LEASE_ID>"` drops the user immediately. Static credential leases last
until the next rotation.

## Prerequisites

- Vault OSS 1.15+ (`vault version`) on `PATH`.
- **A reachable database.** Unlike KV, Transit or PKI, the database engine needs a real database
  server: the dev server only provides Vault, not PostgreSQL. For the walkthrough you need:
  - PostgreSQL 13+ (the walkthrough uses PostgreSQL) reachable from the Vault host, e.g.
    `postgres.example.internal:5432`, database `appdb`, TLS enabled (`sslmode=require`).
  - An admin connection to run [`config/postgres-setup.sql`](config/postgres-setup.sql), which
    creates the `vault_admin` role with `CREATEROLE` (and `CREATEDB` only if you want it to
    create schemas) and the existing `app_static` user.
  - A `vault_admin` password you generate and pass as `<VAULT_DB_PASSWORD>`; it is only needed
    until `database/rotate-root/postgres` runs.
  - MySQL 8 / MariaDB and SQL Server follow the same flow with
    [`config/mysql-connection.json`](config/mysql-connection.json) / [`config/mssql-connection.json`](config/mssql-connection.json)
    — only the DSN, plugin name and SQL statements change.
- Vault server lab: `vault server -dev -dev-listen-address="127.0.0.1:8200"` — **in-memory,
  local development only** for Vault's side; the database is a separate, real server.
- Shell variables (placeholders only):

```bash
export VAULT_ADDR="<VAULT_ADDR>"     # e.g. http://127.0.0.1:8200 for the local dev server only
export VAULT_TOKEN="<TOKEN>"         # dev root token for a throwaway server; never commit a real token
```

## Step-by-step walkthrough

The full runnable sequence (with the SQL bootstrap first) is in
[`examples/basic/README.md`](examples/basic/README.md). Summary:

```bash
# 0. On the database, as an admin: create vault_admin (CREATEROLE) and app_static (see config/postgres-setup.sql).
#    psql "postgresql://<DB_ADMIN>@<DB_HOST>:5432/<DB_NAME>?sslmode=require" -f secrets/database/config/postgres-setup.sql

# 1. Mount and tune the engine (explicit TTLs).
vault secrets enable database
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h database/

# 2. Register the connection with the initial root credentials (placeholders only).
vault write database/config/postgres \
  plugin_name="postgresql-database-plugin" \
  allowed_roles="app-readonly,app-static" \
  connection_url="postgresql://{{username}}:{{password}}@<DB_HOST>:5432/<DB_NAME>?sslmode=require" \
  username="<VAULT_DB_USER>" password="<DB_PASSWORD>" \
  password_policy="db-passwords" verify_connection=true

# 3. Rotate the root password so only Vault knows it.
vault write -f database/rotate-root/postgres

# 4. Dynamic role: 1h default, 24h max, SELECT-only users.
vault write database/roles/app-readonly db_name=postgres \
  default_ttl="1h" max_ttl="24h" \
  creation_statements="CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}'; GRANT SELECT ON ALL TABLES IN SCHEMA public TO \"{{name}}\";" \
  revocation_statements="DROP ROLE IF EXISTS \"{{name}}\";" \
  rollback_statements="DROP ROLE IF EXISTS \"{{name}}\";" \
  renew_statements="ALTER ROLE \"{{name}}\" WITH VALID UNTIL '{{expiration}}';"

# 5. Static role for an existing user: rotate every 24h.
vault write database/static-roles/app-static db_name=postgres \
  username="<STATIC_APP_USER>" rotation_period="24h"

# 6. Read credentials (these are the only calls that return passwords).
vault read database/creds/app-readonly          # username + password + lease_id + lease_duration=3600
vault read database/static-creds/app-static     # username + password + rotation_period + last_vault_rotation

# 7. Lease lifecycle.
vault lease renew "<LEASE_ID>"
vault lease revoke "<LEASE_ID>"                 # drops the dynamic user immediately
vault lease revoke -prefix database/creds/app-readonly

# 8. Force a static password rotation now.
vault write -f database/rotate-role/app-static
```

Policies ([`policies/`](policies/)), each commented line by line:

- [`policies/db-app-readonly.hcl`](policies/db-app-readonly.hcl) — application: read dynamic
  credentials for `app-readonly` only. No role/config access.
- [`policies/db-app-static.hcl`](policies/db-app-static.hcl) — application: read static
  credentials for `app-static` only.
- [`policies/db-admin.hcl`](policies/db-admin.hcl) — database administrator: connections, roles,
  static roles, root/static rotation, reset. No access to credential endpoints.

```bash
vault policy write db-app-readonly policies/db-app-readonly.hcl
vault policy write db-app-static   policies/db-app-static.hcl
vault policy write db-admin        policies/db-admin.hcl

vault token create -policy=db-app-readonly -ttl=15m -display-name=db-app -field=token > /tmp/db-app.token
VAULT_TOKEN="$(cat /tmp/db-app.token)" vault token capabilities database/creds/app-readonly   # [read]
VAULT_TOKEN="$(cat /tmp/db-app.token)" vault token capabilities database/roles/app-readonly   # [deny]
```

## Verification

Read-only checks that never return passwords:

```bash
vault secrets list -detailed | awk 'NR==1 || /^database\//'
vault list database/roles                       # dynamic role names
vault list database/static-roles                # static role names
vault read database/roles/app-readonly          # db_name, default_ttl, max_ttl, credential_type
vault read database/static-roles/app-static     # db_name, username, rotation_period
vault read database/config/postgres | grep -E '^(plugin_name|allowed_roles)\b'   # metadata only
vault list database/config                      # connection names
vault token capabilities database/creds/app-readonly   # [read] or [deny]
```

`verify.sh` runs only the metadata views (`plugin_name`, `allowed_roles`, `db_name`, `default_ttl`,
`max_ttl`, `rotation_period`, `credential_type`) and counts, never the credential endpoints.

```bash
bash verify.sh
```

## Rotation and revocation

- **Dynamic credentials** rotate by design: every read creates a new user. Shorten TTLs
  (`default_ttl="1h"`) rather than rotating; renew only up to `max_ttl`.
- **Revoke a dynamic credential now** — `vault lease revoke "<LEASE_ID>"` runs
  `revocation_statements` and drops the user. `vault lease revoke -prefix database/creds/<role>`
  drops every outstanding user of that role (incident stop button).
- **Rotate the root credential** — `vault write -f database/rotate-root/<conn>`. The new password
  is generated from `password_policy` and never returned; the database's old root password stops
  working immediately. Schedule it with `rotation_period` on the connection if you want it
  automatic.
- **Rotate a static password** — happens automatically every `rotation_period` (or on
  `rotation_schedule` + `rotation_window`); force it with
  `vault write -f database/rotate-role/<role>`. Consumers must re-read
  `database/static-creds/<role>` after rotation — the old password is invalid.
- **Revoke tokens** — `vault token revoke` / `-accessor` / `-prefix`; lease revocation and token
  revocation are separate (`vault lease revoke -prefix` kills database users, `vault token revoke`
  kills API access).
- **Remove resources** — `vault delete database/roles/<role>`,
  `vault delete database/static-roles/<role>`, `vault delete database/config/<conn>`,
  `vault secrets disable database/`, `vault policy delete ...`.

Exact commands, including revoking all leases of a role and verification of removal, are in
[`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `error verifying connection` when writing `database/config/<name>` | Wrong `connection_url` (e.g. `mysql://` instead of the Go DSN), wrong host/port, TLS mismatch, or wrong root username/password. | Fix the URL per plugin (see above), confirm network reachability from the Vault host, then retry with `verify_connection=true`. |
| `permission denied for relation ...` / `must be owner of ...` during role creation | The root user lacks privileges to run `creation_statements` (PostgreSQL `CREATEROLE`, or `GRANT` on objects owned by another role). | Grant the root user `CREATEROLE` and the object privileges (or make it owner of the schema objects); re-run the role write. |
| `role ... is not allowed to use this connection` | `allowed_roles` on the connection does not list the role name. | Add the role name to `allowed_roles` (update `database/config/<name>`; remember the root password is never returned on read and after `rotate-root` it is managed by Vault). |
| `vault read database/creds/<role>` → `permission denied` | Policy grants `database/creds` without the role, or the role/config is missing. | Grant `read` on `database/creds/<role>` and verify with `vault token capabilities database/creds/<role>`. |
| Lease renew fails: `lease is not renewable` or `TTL of ... exceeds the max` | Renewal past `max_ttl` (24h), or the lease was already revoked/expired. | Read a fresh credential instead; keep renewals under `max_ttl`. |
| Orphaned users/logins remain after leases end | `revocation_statements` missing or incomplete (classic for MSSQL: server login not dropped), or the Vault revocation failed while the DB was unreachable. | Write explicit revocation statements for every object created (MySQL `'{{name}}'@'%'`, MSSQL user + login); clean up leftovers manually. |
| Static role: app gets `password authentication failed` | Vault rotated the static password (period elapsed or `rotate-role` run) and the app still uses the cached old one. | Re-read `database/static-creds/<role>` at startup/refresh; alert the app that the old password is dead. |
| `username ... must be unique` / static role creation fails | The static user does not exist in the database or was mistyped, or the root user cannot `ALTER` it. | Create the user first ([`config/postgres-setup.sql`](config/postgres-setup.sql)), verify the exact username, confirm root privileges. |
| `rotate-root` fails with a password-policy error | `password_policy` is missing or the policy rejects the generated password. | Create the policy first ([`config/password-policy.hcl`](config/password-policy.hcl): `vault write sys/policies/password/db-passwords policy=@config/password-policy.hcl`), then run `rotate-root` again. |

## Security notes

- **No static passwords in config.** The root DB password is only used once (to register the
  connection); rotate it immediately and never put it in app config, CI or Helm values.
- **Least privilege on `creation_statements`.** Grant only what the workload needs (`SELECT` on
  specific tables/schemas), never `ALL PRIVILEGES` or superuser. Prefer schema-scoped `GRANT`s.
- **Separate policies per role.** An app that needs `app-readonly` gets `db-app-readonly` and
  nothing else; never grant `database/creds/*` or `database/*` to applications. `db-admin` must
  not include `database/creds/*`.
- **Never reuse the root credential.** Do not create a static role for the Vault root user; the
  root exists only for Vault's user management.
- **Short TTLs + revocation on demand.** `default_ttl="1h"`, `max_ttl="24h"` is a good start;
  `vault lease revoke -prefix database/creds/<role>` is the incident stop button.
- **MSSQL specifics.** Creation makes a server-level login; revocation must `DROP USER` and
  `DROP LOGIN`, otherwise the login outlives the credential. Use `disable_escaping=true` with
  ADO-style connection strings.
- **TLS everywhere.** Use `sslmode=require` (or stricter) for PostgreSQL, TLS for MySQL, and
  encrypted connections for MSSQL. Vault holds powerful DB credentials — protect its own API
  with TLS and audit devices.
- **Audit the credential reads.** Audit logs record every `database/creds/<role>` and
  `database/static-creds/<role>` read; alert on static-creds reads outside deploy windows.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verify: [`verify.sh`](verify.sh) · Rotate/revoke: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling engines: [`secrets/kv/`](../kv/README.md),
  [`secrets/pki/`](../pki/README.md),
  [`secrets/transit/`](../transit/README.md)
- Foundations: [`vault-core/`](../../vault-core/README.md) (tokens, leases, policy language)
- Delivery: [`integrations/vault-agent/`](../../integrations/vault-agent/README.md),
  [`integrations/vault-secrets-operator/`](../../integrations/vault-secrets-operator/README.md),
  [`integrations/cicd/`](../../integrations/cicd/README.md)
- Use cases: [C1.5 dynamic PostgreSQL credentials](../../use-cases/common/C1.5-dynamic-postgresql-credentials.md),
  [M1.11 automated rotation for static roles and KV](../../use-cases/mid/M1.11-automated-rotation-static-roles-kv.md),
  [M1.7 GitLab CI OIDC database credentials](../../use-cases/mid/M1.7-gitlab-ci-oidc-db-creds.md)
