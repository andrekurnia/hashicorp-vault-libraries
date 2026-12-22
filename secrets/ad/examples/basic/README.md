# Active Directory (AD) secrets engine — basic walkthrough

Enable the `ad` secrets engine on a throwaway Vault server, write a least-privilege policy for one role's managed password, mint a scoped application token, and prove with capability checks that the token can only reach `ad/creds/svc-billing`. Everything in Steps 0–8 runs locally and **never contacts Active Directory**.

> **In-memory, local development only.** This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`). Its storage, unseal key and root token live in RAM and vanish when you stop the process. Never point these steps at a shared or production cluster.

> **Deprecated engine, maintenance mode.** The AD secrets engine has been deprecated as of Vault 1.13 and is maintained in maintenance mode (bug and security fixes only, no new features). The steps here work on Vault 1.15+ and stay accurate during that window; new deployments should use the LDAP secrets engine with the Active Directory schema instead.

## Prerequisites

- Vault CLI 1.15+ on `PATH` (`vault version`).
- A POSIX shell (Git Bash on Windows works).
- `jq` is optional; the commands below use plain `grep`/`awk`.
- Steps 0–8 need no Active Directory. The "Reference only — provider-configured flow" section at the end talks to AD and needs a dedicated **non-production** AD domain, a bind account and at least one pre-existing service account if you ever choose to run it.

## Step 0 — Prepare two terminals

```bash
# From the repository root
cd secrets/ad/examples/basic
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
vault policy write ad-creds-app ../../policies/ad-creds-app.hcl
vault policy read ad-creds-app | grep -E '^path |capabilities'
```

The policy grants exactly one capability: `read` on `ad/creds/svc-billing`. Nothing for `ad/roles/*`, `ad/config`, `ad/rotate-root` or `ad/rotate-role/*`.

## Step 4 — Enable the AD engine with bounded TTLs

```bash
vault secrets enable -path=ad -default-lease-ttl=1h -max-lease-ttl=24h ad
vault secrets list -detailed | awk 'NR==1 || /^ad\//'
```

`Max TTL` (24h) is the hard ceiling for anything this mount issues; the mount default (1h) is just a default. No Active Directory is contacted by enabling the mount.

## Step 5 — Mint a narrowly scoped application token

```bash
vault token create \
  -policy=ad-creds-app \
  -ttl=15m \
  -display-name=ad-creds-app \
  -field=token > /tmp/ad-app-token

APP_TOKEN="$(cat /tmp/ad-app-token)"
VAULT_TOKEN="$APP_TOKEN" vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable)"'
```

The token lives 15m, carries only `ad-creds-app` (plus `default`), and is written to a file instead of being echoed into scrollback and shell history.

## Step 6 — Prove least privilege with capability checks

```bash
VAULT_TOKEN="$APP_TOKEN" vault token capabilities ad/creds/svc-billing
VAULT_TOKEN="$APP_TOKEN" vault token capabilities ad/roles/svc-billing
VAULT_TOKEN="$APP_TOKEN" vault token capabilities ad/config
VAULT_TOKEN="$APP_TOKEN" vault token capabilities ad/rotate-root
```

Expected: `[read]`, then `deny`, `deny`, `deny`. The application token can read one role's managed password and nothing else — it cannot inspect or edit roles, read the directory connection, or rotate the bind account.

## Step 7 — Verify

Run the read-only verification script. It checks the mount, config and role metadata (never `bindpass`), and the current token's capabilities, and never reads credentials:

```bash
bash ../../verify.sh
```

Detailed expectations and expected output shape are in the Verification section of [`../../README.md`](../../README.md). Every check should print `[OK]` (or `[INFO]` for AD-only items that are not configured on the dev server), and the script ends with `All ad checks completed.`

## Step 8 — Rotate, revoke and tear down

Rotation, revocation and full teardown commands are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a quick cleanup after this walkthrough:

```bash
vault token revoke "$APP_TOKEN"
rm -f /tmp/ad-app-token
vault secrets disable ad/
vault policy delete ad-creds-app
```

Then press `Ctrl+C` in Terminal 1 to discard the in-memory dev server.

## Reference only — provider-configured flow (not run here)

Steps 0–7 deliberately stop before touching Active Directory. To actually manage a password you need a dedicated non-production AD domain: a bind account whose `binddn` is a full DN identifying exactly one object, LDAPS reachability (or StartTLS) plus the AD CA certificate if it is not publicly trusted, and a pre-existing service account. Replace every `<PLACEHOLDER>` first; none of this runs in the local walkthrough.

```bash
# Reference only — requires a non-production AD domain. NOT executed above.
# Write ad/config with the placeholders from config/ad-config.json. Per the API
# docs this call does NOT validate that the bind credentials are valid or
# sufficiently privileged — the role write below is what proves it.
vault write ad/config @../../config/ad-config.json

# GET ad/config returns binddn, url, userdn, ttl, max_ttl and TLS settings.
# bindpass is never returned.
vault read ad/config

# Create the role: Vault verifies the service account exists in AD, so this
# step fails without directory connectivity.
vault write ad/roles/svc-billing @../../config/role-svc-billing.json
vault read ad/roles/svc-billing      # service_account_name, ttl, last_vault_rotation, password_last_set
vault list ad/roles
```

Expected shape of `vault read ad/roles/svc-billing`: `service_account_name` set to your placeholder UPN, `ttl` `1h`, plus Vault-maintained `last_vault_rotation` and `password_last_set` timestamps.

What the application runs once the role exists (it returns passwords, so treat the output as a live credential):

```bash
# Reference only — returns current_password and last_password for the AD account.
VAULT_TOKEN="$APP_TOKEN" vault read ad/creds/svc-billing
```

- The first read rotates the service account's password if it is older than the role/config `ttl` (1h) and returns the new value as `current_password`, with the previous one as `last_password` for cut-over.
- Further reads inside the TTL return the same `current_password`; rotation is lazy, triggered by the next read after the TTL elapses or by an explicit rotate call.

```bash
# Force a rotation of the svc-billing account's password now.
vault write -f ad/rotate-role/svc-billing

# Rotate the bind account's password (bindpass) to one known only to Vault.
# READ THE CAVEAT FIRST: the official docs list "the rotated bindpass becomes
# unknown to Vault" as a risk, so keep a break-glass AD account that can reset
# the bind account and rewrite ad/config. Returns 204, or 200 with a warning if
# a rotation is already in progress.
vault write -f ad/rotate-root
```

Optional: a library set lends accounts from a pool instead of mapping one role to one account (see [`../../config/library-billing.json`](../../config/library-billing.json) and the `ad/library/:set_name/check-out`, `/check-in` and `/status` endpoints):

```bash
# Reference only — accounts must already exist in AD and belong to only one set.
vault write ad/library/billing @../../config/library-billing.json
vault read ad/library/billing/status
```

## What just happened (why it is designed this way)

- **One path, one capability.** The application policy is `read` on `ad/creds/svc-billing`. Role writes, `ad/config`, `rotate-root`, `rotate-role` and library administration stay with operators, so a compromised app token cannot retarget roles or rotate the bind account.
- **TTLs form a ceiling chain.** Mount `max_lease_ttl` (24h) >= engine `max_ttl` (24h) >= engine `ttl` (1h) >= role `ttl` (1h). The role cannot ask for a longer password lifetime than the engine allows, and the engine cannot exceed the mount.
- **Passwords rotate, accounts are static.** Unlike the AWS/Azure/GCP engines, the AD engine does not create identities: the service account pre-exists and only its password is rotated. Blast radius is therefore the permissions that account holds in AD — keep it narrow.
- **Rotation is lazy and auditable.** A password changes only when a read lands after the TTL, or when an operator calls `rotate-role`; the response carries both `current_password` and `last_password` so an application can cut over without a hard outage.
- **The bind credential never leaves Vault.** Applications never see `binddn`/`bindpass`; `vault read ad/config` omits `bindpass` even for administrators. Treat `rotate-root` as a break-glass operation because the docs warn the rotated secret can become unknown to Vault.
- **Deprecated on purpose.** Because the engine is in maintenance mode, the local walkthrough keeps every AD-touching command isolated and labelled so the pattern can be lifted to the LDAP secrets engine with the Active Directory schema when you migrate.
