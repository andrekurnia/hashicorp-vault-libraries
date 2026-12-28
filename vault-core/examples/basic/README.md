# vault-core — basic walkthrough (dev server, policies, token lifecycle)

This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.
Nothing here touches a real cluster, cloud API or production data.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`), and `jq` (optional, used for parsing).
- A free local port `8200`. No existing `VAULT_ADDR`/`VAULT_TOKEN` in your shell:
  ```bash
  unset VAULT_ADDR VAULT_TOKEN
  ```

## Step 1 — start the in-memory dev server

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Copy the `Root Token:` value printed by the server and export it **only** in your working shell:

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"      # the dev root token printed by the server
vault status                           # Sealed: false, Storage: inmem
```

Prefer the committed config file instead of the `-dev` flag? See
[`../../config/dev-inmem.hcl`](../../config/dev-inmem.hcl) — same in-memory warning applies.

## Step 2 — write the reference policies

```bash
vault policy write app-read-config ../../policies/app-read-config.hcl
vault policy write lease-admin     ../../policies/lease-admin.hcl
vault policy list
vault policy read app-read-config
```

## Step 3 — enable KV v2 and store one non-sensitive example value

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets list -detailed

# Placeholder values only — never put real credentials in documentation or shell history.
vault kv put secret/app/config username="app" password="changeme"
vault kv get -field=username secret/app/config      # prints: app
vault kv metadata get secret/app/config             # version 1, created_time, custom_metadata
```

## Step 4 — issue a scoped service token and verify least privilege

```bash
# Exchange a role for a short-lived token: 15 minute TTL, only the app-read-config policy.
vault token create -policy=app-read-config -ttl=15m -display-name=app-token -field=token > /tmp/app-token
APP_TOKEN="$(cat /tmp/app-token)"

# The scoped token can read the secret...
VAULT_TOKEN="$APP_TOKEN" vault kv get -field=username secret/app/config

# ...and nothing else. `vault token capabilities` answers "what may this token do here?"
VAULT_TOKEN="$APP_TOKEN" vault token capabilities secret/data/app/config   # prints: read
VAULT_TOKEN="$APP_TOKEN" vault token capabilities secret/data/app/other    # prints: deny
VAULT_TOKEN="$APP_TOKEN" vault policy list                                # permission denied (expected)
```

## Step 5 — inspect, renew and revoke

```bash
vault token lookup "$APP_TOKEN"            # ttl, policies=[app-read-config], renewable=true
vault token renew "$APP_TOKEN"             # TTL resets (bounded by max_ttl)
vault token revoke "$APP_TOKEN"            # immediate revocation
vault token lookup "$APP_TOKEN"            # Code: 403, "permission denied" (expected)
rm -f /tmp/app-token
```

With the `lease-admin` policy you can manage any lease created later by dynamic engines
(`database/creds/*`, `aws/creds/*`, …). Tokens are leases too; the same commands work on them:

```bash
vault lease lookup "<LEASE_ID>"            # issue_time / expire_time / renewable
vault lease renew "<LEASE_ID>"             # extend up to the role's max_ttl
vault lease revoke "<LEASE_ID>"            # revoke the lease (and its credential)
vault lease revoke -prefix <MOUNT>/creds/  # revoke every lease under a prefix
```

## Step 6 — verify

Run the read-only checks and compare with the expected result in
[`../../verify.sh`](../../verify.sh):

```bash
bash ../../verify.sh
```

## Step 7 — rotate / revoke / tear down

All teardown and revocation commands (token accessors, policy deletion, mount disable,
process shutdown) are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a dev server,
stopping the process with `Ctrl+C` discards everything because storage is in memory.

## What just happened (why it is designed this way)

- **Deny by default:** the scoped token was issued with exactly one policy; every other path
  returned `deny` from `vault token capabilities`.
- **Short TTLs:** 15 minutes is enough for a config read and small enough that a leaked token
  expires quickly. `max_ttl` caps renewals.
- **KV v2 needs two paths:** `secret/data/<key>` for values and `secret/metadata/<key>` for
  listing/metadata. Forgetting the metadata grant is the most common "why can't I list?" bug.
- **Revocation is immediate:** `vault token revoke` invalidates the token and any leases in its
  tree on the next request — no waiting for TTL expiry.
