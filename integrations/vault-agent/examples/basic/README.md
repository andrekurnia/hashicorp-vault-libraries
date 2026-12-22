# Vault Agent basics — AppRole auto-auth, file sink, cache and rendered templates

This walkthrough runs a real `vault agent` process against a throwaway **in-memory dev
server** (`vault server -dev`). It is **local development only**: the dev server keeps
everything in memory, starts unsealed and prints a root token to the terminal. Read
[`../../README.md`](../../README.md) before adapting any of this to a real host.

You will:

1. start the dev server,
2. enable AppRole, write both policies and store the KV v2 config secret,
3. create the `app` AppRole with short TTLs,
4. deliver the role_id and secret_id to files,
5. start the agent with a path-rewritten copy of [`../../config/agent.hcl`](../../config/agent.hcl),
6. inspect the rendered file, the file sink, the local cache and the agent token's capabilities.

## Prerequisites

- `vault` CLI 1.15 or newer on `PATH` (`vault version`)
- `bash`, `sed`, `curl` and `jq` — the `jq` filters below print key names and metadata only
- Ports `127.0.0.1:8200` (dev server) and `127.0.0.1:8201` (the agent's local listener) free
- Run every command from `integrations/vault-agent/examples/basic`

## Step 1 — start the in-memory dev server

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY. Leave it running.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

```bash
# Terminal 2 — run every remaining command from integrations/vault-agent/examples/basic.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"      # the dev root token printed by the server
vault status
```

## Step 2 — enable AppRole, write the policies and the secret

```bash
vault auth enable approle

vault policy write approle-login   ../../policies/approle-login.hcl
vault policy write app-read-config ../../policies/app-read-config.hcl

# Placeholder values only. username/password/endpoint are the keys the template reads.
vault kv put secret/app/config \
  username="app" \
  password="changeme" \
  endpoint="https://api.internal.example"
```

`approle-login` grants only `auth/approle/login` and is meant for identities that must
log in with an AppRole. The agent's own login is unauthenticated, so its token does not
get this policy — see Step 3.

## Step 3 — create the `app` AppRole with explicit, short TTLs

```bash
vault write auth/approle/role/app \
  token_policies="app-read-config" \
  token_ttl="20m" \
  token_max_ttl="1h" \
  token_num_uses=0 \
  secret_id_ttl="24h" \
  secret_id_num_uses=0

# Role configuration only: no role_id or secret_id is printed here.
vault read -format=json auth/approle/role/app \
  | jq '{token_policies, token_ttl, token_max_ttl, token_num_uses, secret_id_ttl, secret_id_num_uses, bind_secret_id}'
```

Why these values:

- `token_num_uses=0` is **required** for Vault Agent auto-auth: auto-auth does not support
  tokens with a limited number of uses. The token lifetime is bounded by `token_ttl` and
  `token_max_ttl` instead (`token_max_ttl` defaults to the mount's max lease TTL, so set it).
- `token_ttl="20m"` with `token_max_ttl="1h"` lets auto-auth renew for at most one hour
  before it must log in again.
- `secret_id_num_uses=0` lets the same delivered secret_id be reused for re-authentication;
  `secret_id_ttl="24h"` bounds how long a leaked secret_id stays usable. Rotate the file
  as shown in [`../../rotate-revoke.md`](../../rotate-revoke.md).

## Step 4 — deliver role_id and secret_id to files

```bash
WORKDIR="$HOME/vault-agent-lab"
mkdir -p "$WORKDIR/templates" "$WORKDIR/app"
chmod 700 "$WORKDIR"

vault read -field=role_id auth/approle/role/app/role-id > "$WORKDIR/role-id"
vault write -f -field=secret_id auth/approle/role/app/secret-id > "$WORKDIR/secret-id"
chmod 600 "$WORKDIR/role-id" "$WORKDIR/secret-id"
```

Both files are credentials. On a real host they live at `/etc/vault/role-id` and
`/etc/vault/secret-id` (mode `0600`, owned by the `vault` user) and are written by your
provisioning tooling, not by an operator copying values around.

## Step 5 — start Vault Agent with a rewritten copy of agent.hcl

```bash
cp ../../config/app-config.ctmpl "$WORKDIR/templates/app-config.ctmpl"

# Adapt the checked-in config to this lab. What changes:
#   https://<VAULT_ADDR>    -> http://127.0.0.1:8200   (dev server; plain HTTP on loopback only)
#   127.0.0.1:8200 (listener)-> 127.0.0.1:8201         (8200 is already the dev server)
#   /etc/vault              -> $WORKDIR                (role-id, secret-id, templates)
#   /etc/app                -> $WORKDIR/app            (rendered config destination)
#   /tmp/vault-agent-token  -> $WORKDIR/vault-agent-token (file sink)
sed \
  -e "s#127.0.0.1:8200#127.0.0.1:8201#" \
  -e "s#https://<VAULT_ADDR>#http://127.0.0.1:8200#" \
  -e "s#/etc/vault#$WORKDIR#g" \
  -e "s#/etc/app#$WORKDIR/app#g" \
  -e "s#/tmp/vault-agent-token#$WORKDIR/vault-agent-token#g" \
  -e "s#/run/vault-agent/agent.pid#$WORKDIR/agent.pid#" \
  ../../config/agent.hcl > "$WORKDIR/agent.hcl"

# The rewritten addresses and paths (the checked-in file keeps the https:// placeholder).
grep -nE '^[[:space:]]*(address|source|destination|path|pid_file)' "$WORKDIR/agent.hcl"

# Start the agent in the background. -log-level=debug overrides log_level from the config
# (precedence: config < environment < CLI flags); use info in production.
vault agent -config="$WORKDIR/agent.hcl" -log-level=debug > "$WORKDIR/agent.log" 2>&1 &
AGENT_PID=$!

# Give it a moment to log in, write the sink and render once, then read the log tail.
sleep 3
tail -n 12 "$WORKDIR/agent.log"
```

The lab shell still exports `VAULT_ADDR=http://127.0.0.1:8200`, which is exactly the
`vault.address` in the rewritten copy, so the agent talks to the dev server. Never export
`VAULT_ADDR` pointing at the agent's own listener on a real host — it would proxy to itself.

## Step 6 — use the rendered config, the file sink and the cache

```bash
# 1) Permissions and presence only. Never cat a rendered credential file in a shared terminal.
ls -l "$WORKDIR/vault-agent-token" "$WORKDIR/app/config.json"

# 2) The file sink holds the auto-auth token. Look the token up in Vault; never print it.
AGENT_TOKEN="$(cat "$WORKDIR/vault-agent-token")"
VAULT_TOKEN="$AGENT_TOKEN" vault token lookup -format=json \
  | jq '{display_name, policies, ttl, renewable, num_uses}'

# 3) Ask the agent's local cache for the KV v2 secret. Only key names are printed.
curl -s -H "X-Vault-Token: $AGENT_TOKEN" \
  "http://127.0.0.1:8201/v1/secret/data/app/config" \
  | jq '{path: .data.metadata.path, version: .data.metadata.version, keys: (.data.data | keys)}'

# 4) Least privilege: probe what the agent token may do. Expect read, list, read, deny.
for p in secret/data/app/config secret/metadata/app database/creds/app auth/approle/login; do
  printf '  %-28s -> %s\n' "$p" "$(VAULT_TOKEN="$AGENT_TOKEN" vault token capabilities "$p")"
done
```

The cache response is the same shape Vault returns for `GET /v1/secret/data/app/config`:
KV v2 values sit under `data.data`. The token in the sink is the agent's own token, so
step 4 shows exactly what a leaked agent token could reach.

## Step 7 — verify

```bash
AGENT_TOKEN_FILE="$WORKDIR/vault-agent-token" bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only and prints no secret values: it checks
the policies, the AppRole role configuration, KV metadata and, when it can read the file
sink, the agent token's metadata and capability probes.

## Step 8 — rotate, revoke and tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md): it stops the agent, rotates the
secret_id and role_id, revokes AppRole tokens and leases, rotates the KV secret, removes
the lab files and deletes the Vault-side objects.

## What just happened (why it is designed this way)

- **One job per policy.** `approle-login` can only call `auth/approle/login`;
  `app-read-config` can only read one KV v2 secret, its metadata, list one directory and
  read one dynamic database role. No wildcards, no write paths on the workload token.
- **The agent token cannot mint tokens.** `auth/approle/login` answers `deny` for the
  agent token because the login policy is not attached to the role.
- **Short, explicit TTLs everywhere.** Token `20m`/`1h`, secret_id `24h`; auto-auth renews
  the token until the max TTL and then logs in again.
- **Rendered files are private.** `perms = "0600"`, `backup = true` and
  `error_on_missing_key = true` keep a bad render from producing an empty credential file.
- **One login serves every read.** Templates read through the in-memory cache, and the
  loopback listener exposes that cache to local processes. `use_auto_auth_token = true`
  attaches the auto-auth token to listener requests that arrive without one.
- **Renewal is deterministic.** Leased dynamic secrets are re-fetched at ~90% of their TTL
  and static KV v2 values every `static_secret_render_interval` (5m here), so the file on
  disk is never older than the configured interval.
- **For one-shot rendering** set `exit_after_auth = true`: the agent logs in, writes its
  sink, renders its templates and exits 0 — the right mode for an init container or a
  `Type=oneshot` systemd unit.
