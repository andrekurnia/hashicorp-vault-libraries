# GCP secrets engine — basic walkthrough

Enable the `gcp` secrets engine on a throwaway Vault server, write two least-privilege policies (one per roleset endpoint), mint scoped tokens and prove with capability checks that each token can read exactly one secret path. Steps 0–8 run locally and **never call GCP**; the provider-configured commands (`gcp/config`, `gcp/roleset`) are isolated in a reference section because they need a real GCP project.

> **In-memory, local development only.** This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`). Its storage, unseal key and root token live in RAM and vanish when you stop the process. Never point these steps at a shared or production cluster.

## Prerequisites

- Vault CLI 1.15+ on `PATH` (`vault version`).
- A POSIX shell (Git Bash on Windows works).
- `jq` is optional; the commands below use plain `grep`/`awk`.
- Steps 0–8 need no GCP account. Only the "Reference only — provider-configured flow" section at the end talks to GCP and needs a dedicated **non-production** GCP project plus a service account key for Vault.

## Step 0 — Prepare two terminals

```bash
# From the repository root
cd secrets/gcp/examples/basic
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

## Step 3 — Write the application policies

```bash
vault policy write gcp-access-token-app ../../policies/gcp-access-token-app.hcl
vault policy write gcp-sa-key-app ../../policies/gcp-sa-key-app.hcl
vault policy list
```

- `gcp-access-token-app` grants `read` on `gcp/roleset/app-token/token` only (the short-lived OAuth2 token endpoint).
- `gcp-sa-key-app` grants `read` on `gcp/roleset/app-key/key` only (the leased service account key endpoint).

Keeping them separate means a workload that only needs an access token can never download a service account key.

## Step 4 — Enable the GCP engine with bounded TTLs

```bash
vault secrets enable -path=gcp -default-lease-ttl=1h -max-lease-ttl=24h gcp
vault secrets list -detailed | awk 'NR==1 || /^gcp\//'
```

`Max TTL` (24h) is the mount-wide ceiling for any lease. Service account key leases are bounded by `gcp/config` `ttl` (1h) / `max_ttl` (4h); access tokens have a fixed one-hour lifetime and ignore these TTLs.

## Step 5 — Mint two narrowly scoped application tokens

```bash
vault token create \
  -policy=gcp-access-token-app \
  -ttl=15m \
  -display-name=gcp-access-token-app \
  -field=token > /tmp/gcp-token-app-token

vault token create \
  -policy=gcp-sa-key-app \
  -ttl=15m \
  -display-name=gcp-sa-key-app \
  -field=token > /tmp/gcp-key-app-token

TOKEN_APP="$(cat /tmp/gcp-token-app-token)"
KEY_APP="$(cat /tmp/gcp-key-app-token)"
```

Each token lives 15m, carries only its one policy (plus `default`), and is written to a file instead of being echoed into scrollback.

## Step 6 — Prove least privilege and separation with capability checks

```bash
VAULT_TOKEN="$TOKEN_APP" vault token capabilities gcp/roleset/app-token/token
VAULT_TOKEN="$TOKEN_APP" vault token capabilities gcp/roleset/app-key/key
VAULT_TOKEN="$TOKEN_APP" vault token capabilities gcp/roleset/app-token

VAULT_TOKEN="$KEY_APP" vault token capabilities gcp/roleset/app-key/key
VAULT_TOKEN="$KEY_APP" vault token capabilities gcp/roleset/app-token/token
VAULT_TOKEN="$KEY_APP" vault token capabilities gcp/config
```

Expected: `[read]`, `deny`, `deny` for the first token, then `[read]`, `deny`, `deny` for the second. Neither token can list or edit rolesets, read the root config, or call `rotate-root`.

## Step 7 — Verify

Run the read-only verification script. It checks the mount, policies, capability probes and (when configured) roleset metadata, and never reads a key or token from the roleset endpoints:

```bash
bash ../../verify.sh
```

On the dev-only walkthrough every check prints `[OK]` or `[INFO]` (config and roleset checks are skipped with `[INFO]` because no GCP credentials are configured), and the script ends with `All gcp checks completed.` Full expectations are in the Verification section of [`../../README.md`](../../README.md).

## Step 8 — Rotate, revoke and tear down

Rotation, lease/token revocation and full teardown commands are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a quick cleanup after this walkthrough:

```bash
vault token revoke "$TOKEN_APP"
vault token revoke "$KEY_APP"
rm -f /tmp/gcp-token-app-token /tmp/gcp-key-app-token
vault secrets disable gcp/
vault policy delete gcp-access-token-app gcp-sa-key-app
```

Then press `Ctrl+C` in Terminal 1 to discard the in-memory dev server.

## Reference only — provider-configured flow (not run here)

The commands below talk to GCP. They are shown for orientation, require placeholders to be filled in, and are **not** part of this local walkthrough. Use only a dedicated non-production GCP project.

```bash
# Reference only — requires a non-production GCP project. NOT executed above.
# 1. Root credential: the service account key JSON for the Vault service account.
#    On the CLI, credentials=@<file> reads the key file contents.
vault write gcp/config \
  credentials=@"<GCP_CREDENTIALS_FILE>" \
  ttl=1h \
  max_ttl=4h
# GET gcp/config returns ttl and max_ttl only; credentials are omitted from the response.
vault read gcp/config

# 2. Rolesets. bindings is an HCL (or JSON) document; the JSON payloads in config/
#    carry the same bindings (BigQuery dataViewer on one dataset) as a string.
vault write gcp/roleset/app-token @../../config/roleset-access-token.json
vault write gcp/roleset/app-key @../../config/roleset-sa-key.json
vault read gcp/roleset/app-token
vault read gcp/roleset/app-key
vault list gcp/rolesets

# 3. Optional: rotate the root service account key; the old key is deleted and only
#    Vault knows the new one. Valid only when gcp/config was set with credentials.
vault write -f gcp/config/rotate-root

# 4. What the applications run once the rolesets exist.
#    access_token: OAuth2 token, fixed 1h lifetime, non-renewable, non-revocable.
VAULT_TOKEN="$TOKEN_APP" vault read gcp/roleset/app-token/token
#    service_account_key: JSON key, lease ttl 1h by default, renewable up to max_ttl 4h.
VAULT_TOKEN="$KEY_APP" vault read gcp/roleset/app-key/key
```

Expected response shapes:

- `vault read gcp/roleset/app-token` → `secret_type` `access_token`, `service_account_email`, `service_account_project`, `bindings`, `token_scopes`.
- `vault read gcp/roleset/app-token/token` → an OAuth2 access token valid for about an hour.
- `vault read gcp/roleset/app-key/key` → a service account key JSON (`private_key_data`, `key_algorithm`, `key_type`) under a 1h lease.

Remember: updating a roleset's `bindings` effectively revokes secrets generated under that roleset, and `secret_type` / `project` cannot be changed after creation.

## What just happened (why it is designed this way)

- **Two secret types, two blast radii.** `access_token` gives a fixed one-hour OAuth2 token that is never stored and never renewable. `service_account_key` hands out a key file under a 1h lease capped at 4h by `gcp/config`. Putting them behind separate rolesets and separate policies means a compromised token-serving app cannot download a key.
- **Bindings, not tokens, define access.** The roleset's service account holds `roles/bigquery.dataViewer` on a single dataset. Even a valid token can only read that dataset.
- **TTL layering.** Mount ceiling 24h ≥ `gcp/config` `max_ttl` 4h ≥ `gcp/config` `ttl` 1h. Access tokens sit outside that ladder with a fixed 1h lifetime; keep them short by design, not by configuration.
- **One path, one capability per policy.** `gcp/roleset/app-token/token` and `gcp/roleset/app-key/key` are the only paths granted; roleset and config administration stay with operators.
- **Roleset writes are a rotation event.** Changing `bindings` revokes what the roleset issued, which makes permission changes fail closed rather than leaving old credentials valid.
- **Root credential stays in Vault.** `gcp/config` never returns `credentials`, and `rotate-root` replaces the root key and deletes the old one.
