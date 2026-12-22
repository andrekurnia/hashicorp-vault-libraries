# telemetry — rotate, revoke and tear down

Everything below is destructive by design. Run it deliberately with an operator token (or the
dev-server root token) from a shell where `VAULT_ADDR` points at the right cluster.

## 1. Rotate the metrics scrape token

The scrape token is a normal service token bound to the `metrics-reader` policy. Rotate it on a
schedule (for example every 24h, or hourly) and immediately if the token file was exposed.

```bash
# 1. Issue a fresh token with explicit TTLs (1h TTL, 24h hard cap).
vault token create -policy=metrics-reader -ttl=1h -max-ttl=24h \
  -display-name=prometheus-scrape -field=token > /tmp/vault-metrics-token.new

# 2. Record the old token's accessor BEFORE replacing the file, so you can revoke it by accessor
#    without ever printing the token value again.
vault token lookup -format=json "$(cat /tmp/vault-metrics-token)" | grep -E '"accessor"'

# 3. Atomically replace the file Prometheus reads (mode 0400, owned by the prometheus user),
#    then revoke the previous token by accessor.
vault token revoke -accessor "<OLD_ACCESSOR>"

# 4. Confirm the old token is gone and the new one is valid.
vault token lookup "$(cat /tmp/vault-metrics-token)" | grep -E 'policies|ttl|expire_time'
rm -f /tmp/vault-metrics-token.new
```

If the scrape token is stored in a secret manager or Vault Agent template rather than a file on
the Prometheus host, update the source and let the agent re-render the file; the Vault-side
steps (create, revoke old by accessor) stay the same.

Alternative: use a periodic token (`vault token create -policy=metrics-reader -period=1h
-max-ttl=24h`) and let the scraper renew it up to `max_ttl`; after that, re-issue and revoke the
old token as above.

## 2. Revoke tokens bound to metrics-reader

```bash
# List token accessors (requires sudo capability on auth/token/accessors; the dev root token
# has it). Accessors are safe to display: they cannot be used as tokens.
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke a single token by accessor (also revokes any child tokens).
vault token revoke -accessor "<ACCESSOR>"

# Or revoke by token value when you still hold it.
vault token revoke "$VAULT_TOKEN"
```

To find which accessors belong to scrape tokens, look them up before revoking:

```bash
vault token lookup -accessor "<ACCESSOR>" | grep -E 'display_name|policies|ttl|expire_time'
```

## 3. Rotate the policy

Policy changes take effect for existing tokens on their next request; no token re-issue needed
unless you changed which paths are allowed.

```bash
vault policy write metrics-reader ./policies/metrics-reader.hcl
vault policy read metrics-reader
```

## 4. Remove the example artefacts

```bash
# Revoke every scrape token first (step 2), then delete the policy.
vault policy delete metrics-reader

# Confirm removal.
vault policy list
```

If you enabled unauthenticated metrics on a listener, remove the block and reload Vault:

```bash
# Edit /etc/vault.d/vault.hcl, remove (or set to false):
#   listener "tcp" { telemetry { unauthenticated_metrics_access = true } }
# Then reload the service (SIGHUP) on each node, one at a time:
sudo systemctl reload vault
vault read sys/health | grep -E 'sealed|version'
```

Also remove the Prometheus artefacts that reference the old token:

```bash
# On the Prometheus host (paths from config/prometheus-scrape.yml):
#   remove the vault job from prometheus.yml, the bearer token file, and alert-rules.yml,
#   then reload Prometheus:  curl -X POST http://127.0.0.1:9090/-/reload
```

## 5. Verify the teardown

```bash
vault policy list                                   # metrics-reader no longer listed
vault token lookup "<OLD_TOKEN>"                    # Code: 403, permission denied (expected)
vault list auth/token/accessors | grep "<OLD_ACCESSOR>" || echo "accessor gone"
bash ./verify.sh                                    # policy check should now report [FAIL]
```

## 6. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Storage is in memory, so tokens,
policies and metrics disappear with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR
rm -f /tmp/vault-metrics-token /tmp/vault-metrics-token.new
```
