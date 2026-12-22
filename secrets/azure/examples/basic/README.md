# Azure secrets engine — basic walkthrough

Enable the `azure` secrets engine on a throwaway Vault server, write a least-privilege policy, mint a scoped token and prove with capability checks that it can only read one role's credentials. Steps 0–8 run locally and **never call Azure**. The provider-configured commands (`azure/config`, `azure/roles`) are isolated in a clearly-labelled reference section because they require a real Azure subscription and are not runnable against the dev server.

> **In-memory, local development only.** This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`). Its storage, unseal key and root token live in RAM and vanish when you stop the process. Never point these steps at a shared or production cluster.

## Prerequisites

- Vault CLI 1.15+ on `PATH` (`vault version`).
- A POSIX shell (Git Bash on Windows works).
- `jq` is optional; the commands below use plain `grep`/`awk`.
- Steps 0–8 need no Azure account. Only the "Reference only — provider-configured flow" section at the end talks to Azure and needs a dedicated **non-production** Azure subscription plus an Azure AD application registration for Vault.

## Step 0 — Prepare two terminals

```bash
# From the repository root
cd secrets/azure/examples/basic
unset VAULT_ADDR VAULT_TOKEN
```

## Step 1 — Start a throwaway Vault server (Terminal 1)

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
# Storage, unseal key and root token live in RAM and disappear on Ctrl+C.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Leave Terminal 1 running. It prints an `Unseal Key` and a `Root Token`.

## Step 2 — Point the CLI at the dev server (Terminal 2)

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"   # the root token printed by the dev server
vault status
```

`vault status` should report `Initialized true`, `Sealed false`.

## Step 3 — Write the application policy

```bash
vault policy write azure-creds-app ../../policies/azure-creds-app.hcl
vault policy list
```

The policy grants exactly one capability: `read` on `azure/creds/app-reader`.

## Step 4 — Enable the Azure engine with bounded TTLs

```bash
vault secrets enable -path=azure -default-lease-ttl=1h -max-lease-ttl=24h azure
vault secrets list -detailed | awk 'NR==1 || /^azure\//'
```

`Max TTL` (24h) is the hard ceiling for any lease this mount can issue; the role's `max_ttl` (2h in the sample payload) sits below it.

## Step 5 — Mint a narrowly scoped application token

```bash
vault token create \
  -policy=azure-creds-app \
  -ttl=15m \
  -display-name=azure-creds-app \
  -field=token > /tmp/azure-app-token

APP_TOKEN="$(cat /tmp/azure-app-token)"
VAULT_TOKEN="$APP_TOKEN" vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable)"'
```

The token lives 15m, carries only `azure-creds-app` (plus `default`), and is written to a file instead of being echoed into scrollback.

## Step 6 — Prove least privilege with capability checks

```bash
VAULT_TOKEN="$APP_TOKEN" vault token capabilities azure/creds/app-reader
VAULT_TOKEN="$APP_TOKEN" vault token capabilities azure/roles/app-reader
VAULT_TOKEN="$APP_TOKEN" vault token capabilities azure/config
VAULT_TOKEN="$APP_TOKEN" vault token capabilities sys/leases/renew
```

Expected: `[read]`, then `deny`, `deny`, `deny`. The application token can request credentials for one role and nothing else.

## Step 7 — Verify

Run the read-only verification script. It checks the mount, policy presence and capability probes, and never reads credentials:

```bash
bash ../../verify.sh
```

On the dev-only walkthrough every check prints `[OK]` or `[INFO]` (the root config and role checks are skipped with `[INFO]` because no Azure subscription is configured), and the script ends with `All azure checks completed.` Full expectations are in the Verification section of [`../../README.md`](../../README.md).

> **Why no role on the dev server?** Unlike the AWS engine, writing `azure/roles/<name>` calls Azure to resolve each `role_name` and `scope`, and reading a role requires a configured client. Both therefore belong to the provider-configured reference section below, not to the local walkthrough.

## Step 8 — Rotate, revoke and tear down

Rotation, lease/token revocation and full teardown commands are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a quick cleanup after this walkthrough:

```bash
vault token revoke "$APP_TOKEN"
rm -f /tmp/azure-app-token
vault secrets disable azure/
vault policy delete azure-creds-app
```

Then press `Ctrl+C` in Terminal 1 to discard the in-memory dev server.

## Reference only — provider-configured flow (not run here)

The commands below talk to Azure. They are shown for orientation, require placeholders to be filled in, and are **not** part of this local walkthrough. Use only a dedicated non-production subscription.

```bash
# Reference only — requires a non-production Azure subscription. NOT executed above.
# 1. Root credential: subscription + an Azure AD app registration allowed to create
#    applications, service principals and role assignments on the target scope.
vault write azure/config @../../config/config-root.json

# GET azure/config returns subscription_id, tenant_id, client_id, environment and
# root_password_ttl; client_secret is never returned.
vault read azure/config

# 2. Role: Reader on one resource group, ttl 1h, max_ttl 2h.
#    azure_roles must be a JSON-encoded STRING, as in the payload file.
vault write azure/roles/app-reader @../../config/role-app-reader.json
vault read azure/roles/app-reader
vault list azure/roles

# 3. Optional: rotate the root application's client secret; afterwards only Vault knows it.
vault write -f azure/rotate-root

# 4. What the application runs once the role exists. The response contains a
#    temporary service principal's client_id and client_secret plus a 1h lease.
VAULT_TOKEN="$APP_TOKEN" vault read azure/creds/app-reader
```

Expected response of the last command: `client_id`, `client_secret` and a lease of 1h; renewals stop at 2h. Lease expiry or revocation deletes the temporary application, service principal and role assignment in Azure.

## What just happened (why it is designed this way)

- **Two TTL levels.** Mount `max_lease_ttl` (24h) bounds the role `max_ttl` (2h), and the role `ttl` (1h) is what a fresh lease gets. Credentials cannot outlive the tightest ceiling no matter who edits a role later.
- **Temporary principals, not shared secrets.** Each lease gets its own Azure AD application scoped to one resource group with `Reader`. Revocation deletes that principal instead of leaving a dormant credential behind.
- **One path, one capability.** The app policy is `read` on `azure/creds/app-reader`; role writes, `azure/config` and `rotate-root` remain operator-only, so a stolen app token cannot widen access or extract the root credential.
- **The root secret never leaves Vault.** `vault read azure/config` omits `client_secret`, and `rotate-root` replaces the secret with one known only to Vault.
- **15-minute token, 1-hour credential.** The Vault token expires quickly; the Azure credential it can fetch is short-lived and cleanup is automatic.
