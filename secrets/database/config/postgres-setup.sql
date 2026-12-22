-- secrets/database/config/postgres-setup.sql
-- One-time bootstrap on the PostgreSQL server (run as an admin, e.g. the database owner or a
-- superuser). Creates the two roles the Vault database engine needs:
--   1. vault_admin  - the dedicated Vault "root" user. Vault uses it to CREATE/DROP the
--                     dynamic users and to ALTER the static user's password. It only needs
--                     CREATEROLE plus the privileges its statements exercise (GRANT SELECT
--                     on the application schema objects).
--   2. app_static   - an EXISTING application user adopted by the static role "app-static".
--                     Vault will rotate its password on creation of the static role and
--                     every rotation_period (24h) afterwards.
--
-- Replace every <PLACEHOLDER> before running. Never commit real passwords.
-- Run with:
--   psql "postgresql://<DB_ADMIN>@<DB_HOST>:5432/<DB_NAME>?sslmode=require" -f postgres-setup.sql

-- 1. Vault root user. LOGIN + CREATEROLE lets it manage dynamic users;
--    NOSUPERUSER / NOCREATEDB keep it minimal. The password is rotated by Vault
--    (`vault write -f database/rotate-root/postgres`) right after the connection is created.
CREATE ROLE vault_admin WITH LOGIN CREATEROLE NOSUPERUSER NOCREATEDB PASSWORD '<VAULT_DB_PASSWORD>';

-- Vault's dynamic users only run SELECT on the public schema tables.
GRANT USAGE ON SCHEMA public TO vault_admin;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO vault_admin;

-- Make future tables in public readable by dynamic users as well (optional, recommended
-- if the application schema changes; otherwise re-grant after migrations).
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO vault_admin;

-- 2. Existing application user for the static role "app-static".
--    Its password here is a placeholder: Vault rotates it immediately when the static role
--    is created, so this value is only needed to satisfy the NOT NULL constraint.
CREATE ROLE app_static WITH LOGIN PASSWORD '<STATIC_INITIAL_PASSWORD>';
GRANT USAGE ON SCHEMA public TO app_static;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_static;

-- 3. Verify (read-only, no passwords shown).
SELECT rolname, rolcanlogin, rolcreaterole, rolsuper
FROM pg_roles
WHERE rolname IN ('vault_admin', 'app_static')
ORDER BY rolname;
