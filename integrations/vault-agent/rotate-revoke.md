# Rotating and revoking — Vault Agent

Commands assume `VAULT_ADDR` points at your Vault server and `VAULT_TOKEN` is an operator
token allowed to manage the `app` AppRole, the two example policies and the KV secret.
The lab shell from [`examples/basic/README.md`](examples/basic/README.md) also exports
`WORKDIR` (its scratch directory) and `AGENT_PID` (the background agent). Adjust host
paths when you work against a real installation.

Never echo a role_id, secret_id or token to a shared terminal; the commands below write
them to owner-only files or revoke them.

## 1. Stop the agent before revoking its token

Auto-auth keeps renewing its token and logs in again if renewal is denied, so revoke the
token only after the agent is stopped — otherwise it simply obtains a new one.

```bash
# Lab shell: stop the background agent started in the walkthrough.
kill "$AGENT_PID"

# Real host:
# sudo systemctl stop vault-agent
```

## 2. Rotate the AppRole secret_id

```bash
# Issue a new secret_id. The role's secret_id_ttl and secret_id_num_uses apply.
vault write -f -field=secret_id auth/approle/role/app/secret-id > /etc/vault/secret-id.new
chmod 600 /etc/vault/secret-id.new
mv /etc/vault/secret-id.new /etc/vault/secret-id    # atomic replace on the same filesystem

# Lab: the rewritten agent.hcl points at $WORKDIR/secret-id instead of /etc/vault/secret-id.
vault write -f -field=secret_id auth/approle/role/app/secret-id > "$WORKDIR/secret-id.new"
chmod 600 "$WORKDIR/secret-id.new"
mv "$WORKDIR/secret-id.new" "$WORKDIR/secret-id"

# Start the agent again so it logs in with the new secret_id.
# sudo systemctl start vault-agent
```

### Destroy the secret_ids that were valid before the rotation

```bash
# Accessors are identifiers, not secrets: listing them is safe.
vault list -format=json auth/approle/role/app/secret-id | jq -r '.[]'

# Destroy one secret_id by its accessor (it can no longer be used to log in).
vault write auth/approle/role/app/secret-id-accessor/destroy \
  secret_id_accessor="<SECRET_ID_ACCESSOR>"
```

### Rotate the role_id (only if it leaked)

```bash
# Set a new custom role_id; the previous role_id stops working immediately.
vault write auth/approle/role/app/role-id role_id="<NEW_ROLE_ID>"

# Write the new role_id to the delivered file, then restart the agent as above.
vault read -field=role_id auth/approle/role/app/role-id > /etc/vault/role-id.new
chmod 600 /etc/vault/role-id.new
mv /etc/vault/role-id.new /etc/vault/role-id
```

## 3. Revoke tokens issued by the AppRole

```bash
# List accessors of every token and show the AppRole logins only (no token values printed).
vault list -format=json auth/token/accessors | jq -r '.[]' | while read -r acc; do
  vault token lookup -accessor "$acc" -format=json \
    | jq -r 'select(.data.path | startswith("auth/approle/login")) | "\(.data.accessor) \(.data.display_name) ttl=\(.data.ttl)"'
done

# Revoke one token by accessor, or every token under the AppRole login prefix at once.
vault token revoke -accessor "<ACCESSOR>"
vault token revoke -prefix auth/approle/login/

# Lab: the token cached in the file sink is revoked the same way.
AGENT_TOKEN="$(cat "$WORKDIR/vault-agent-token")"
vault token revoke "$AGENT_TOKEN"
```

## 4. Revoke leases created through the agent

Dynamic secrets (the optional `db-creds` template) and cached leases live under Vault's
lease table. KV v2 reads have no lease to revoke; rotating the KV value is section 5.

```bash
# Renew instead of revoking when the application needs a longer window (bounded by the
# role's max TTL, e.g. default_lease_ttl / max_lease_ttl on the database role).
vault lease renew -increment=30m "<LEASE_ID>"

# Revoke a single lease, or every lease issued for the database role.
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix database/creds/app
```

## 5. Rotate the KV v2 config secret

```bash
# Write a new version of the secret; KV v2 keeps the previous version in its history.
vault kv put secret/app/config \
  username="app" \
  password="<NEW_DB_PASSWORD>" \
  endpoint="https://api.internal.example"

# Version history and metadata (never values).
vault kv metadata get secret/app/config

# Permanently destroy a version that must not be recoverable, or roll back to a good one.
vault kv destroy -versions=<VERSION> secret/app/config
vault kv rollback -version=<VERSION> secret/app/config
```

The agent re-fetches non-leased KV v2 secrets every `static_secret_render_interval`
(`5m` in [`config/agent.hcl`](config/agent.hcl)). To pick up a new version immediately,
restart the agent (`sudo systemctl restart vault-agent`).

## 6. Rotate a compromised operator or root token

The dev root token in the walkthrough is disposable: stop the dev server and it is gone.
For a real cluster, follow [`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md)
and revoke the old token only after the replacement works.

```bash
# Real cluster only: revoke the old operator token by accessor once the new one is in use.
vault token revoke -accessor "<OLD_ACCESSOR>"
```

## 7. Remove the example artefacts

```bash
# Lab shell: token sink, rendered config, credentials, pid file and scratch directory.
rm -f "$WORKDIR/vault-agent-token" "$WORKDIR/app/config.json" "$WORKDIR/app/db-creds.json"
rm -f "$WORKDIR/role-id" "$WORKDIR/secret-id" "$WORKDIR/agent.pid" "$WORKDIR/agent.log"
rm -rf "$WORKDIR"

# Real host: stop and disable the unit, then remove credentials and rendered files.
# sudo systemctl disable --now vault-agent
# sudo rm -f /etc/systemd/system/vault-agent.service
# sudo rm -f /etc/vault/role-id /etc/vault/secret-id /tmp/vault-agent-token
# sudo rm -rf /etc/vault/templates /etc/app
# sudo systemctl daemon-reload
```

## 8. Remove the Vault-side objects

```bash
vault delete auth/approle/role/app
vault auth disable approle/
vault policy delete approle-login app-read-config
vault kv metadata delete secret/app/config
vault secrets disable secret/

# Confirm the removals.
vault auth list
vault policy list
vault secrets list
```

## 9. Stop the in-memory dev server

```bash
# Terminal 2: clear the exported credentials from the shell.
unset VAULT_TOKEN VAULT_ADDR AGENT_TOKEN

# Terminal 1: press Ctrl+C. The dev server is in-memory, so everything in it is discarded.
```
