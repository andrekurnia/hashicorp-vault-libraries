# telemetry — basic walkthrough (dev server, scrape token, Prometheus endpoint)

This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.
Nothing here touches a real cluster, a real Prometheus server or production data.

You will write the `metrics-reader` policy, issue a short-lived scrape token, read
`sys/metrics` in JSON and Prometheus format, and confirm the token can do nothing else.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`); `curl` (shipped with most systems) and
  optionally `jq` for shaping JSON.
- A free local port `8200`. Start from a clean shell:
  ```bash
  unset VAULT_ADDR VAULT_TOKEN SCRAPE_TOKEN
  ```

## Step 1 — start the in-memory dev server

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

The server prints an `Unseal Key:` and a `Root Token:`. You only need the root token here;
export it in a second terminal:

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"      # the dev root token printed by the server
vault status                           # Sealed: false, Storage: inmem
```

## Step 2 — write the metrics-reader policy

```bash
vault policy write metrics-reader ../../policies/metrics-reader.hcl
vault policy list
vault policy read metrics-reader
```

Expected: the policy lists only `sys/metrics` (`read`, `list`), `sys/health` (`read`) and
`sys/seal-status` (`read`).

## Step 3 — issue a short-lived scrape token

```bash
# 1 hour TTL, hard cap 24 hours, only the metrics-reader policy. The token value goes to a file
# (never into shell history or documentation).
vault token create -policy=metrics-reader -ttl=1h -max-ttl=24h \
  -display-name=prometheus-scrape -field=token > /tmp/vault-metrics-token
SCRAPE_TOKEN="$(cat /tmp/vault-metrics-token)"
vault token lookup "$SCRAPE_TOKEN" | grep -E 'display_name|policies|ttl|expire_time|renewable'
```

## Step 4 — read health and metrics with the scrape token

```bash
# Health: a tiny payload with sealed/initialized/standby/version.
VAULT_TOKEN="$SCRAPE_TOKEN" vault read sys/health

# Seal status: initialized, sealed, progress, n, t, version.
VAULT_TOKEN="$SCRAPE_TOKEN" vault read sys/seal-status

# Metrics as JSON (the default format). This is read-only operational data: counters, gauges
# and timers — no secret values.
VAULT_TOKEN="$SCRAPE_TOKEN" vault read sys/metrics | head -40
```

## Step 5 — fetch Prometheus format exactly as Prometheus will

```bash
curl -sS -H "X-Vault-Token: $SCRAPE_TOKEN" \
  "$VAULT_ADDR/v1/sys/metrics?format=prometheus" \
  | grep -E '^vault_(core_unsealed|core_active|expire_num_leases|token_count|core_in_flight_requests)'
```

Expected shape (values depend on activity; a fresh dev server is unsealed and active):

```text
vault_core_unsealed 1
vault_core_active 1
vault_expire_num_leases 0
vault_core_in_flight_requests 0
vault_token_count 2
```

The same response is returned when the request sends `Accept: prometheus/telemetry` instead of
the `format=prometheus` query parameter. Metric names with dots (from `vault read sys/metrics`)
become underscore names in this format (`vault.core.unsealed` → `vault_core_unsealed`).

Optional: create a little activity so more metrics appear. The mount sets explicit TTLs, and the
value is a placeholder:

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/telemetry-demo value="changeme"
vault kv get -field=value secret/telemetry-demo      # prints: changeme
curl -sS -H "X-Vault-Token: $SCRAPE_TOKEN" "$VAULT_ADDR/v1/sys/metrics?format=prometheus" \
  | grep -E '^vault_route_(read|create)_secret' | head -5
```

## Step 6 — confirm least privilege

```bash
# Allowed paths: the scrape token holds exactly [read list] on sys/metrics and [read] on the two
# status endpoints.
VAULT_TOKEN="$SCRAPE_TOKEN" vault token capabilities sys/metrics          # [read list]
VAULT_TOKEN="$SCRAPE_TOKEN" vault token capabilities sys/seal-status      # [read]

# Anything else is denied: no secret reads, no policy or mount access.
VAULT_TOKEN="$SCRAPE_TOKEN" vault token capabilities secret/data/telemetry-demo   # [deny]
VAULT_TOKEN="$SCRAPE_TOKEN" vault secrets list                           # permission denied (expected)
VAULT_TOKEN="$SCRAPE_TOKEN" vault policy list                            # permission denied (expected)
```

## Step 7 — verify

Run the read-only checks and compare with the expected `[OK]` lines: [`../../verify.sh`](../../verify.sh).

```bash
# With the operator/root token in VAULT_TOKEN: all checks, including the policy check.
VAULT_TOKEN="<ROOT_TOKEN>" bash ../../verify.sh

# With only the scrape token: everything except the policy listing still passes.
VAULT_TOKEN="$SCRAPE_TOKEN" bash ../../verify.sh
```

`verify.sh` prints `[OK]`/`[FAIL]` per check: initialized + unsealed, policy exists, sys/health,
sys/seal-status, presence of `vault.core.unsealed`, `vault.core.active`,
`vault.expire.num_leases` and `vault.token.count` in the metrics output, capability probes and
token metadata. It never prints secret values.

Production artefacts from this topic that you would deploy next:
[`../../config/telemetry-stanza.hcl`](../../config/telemetry-stanza.hcl),
[`../../config/prometheus-scrape.yml`](../../config/prometheus-scrape.yml) and
[`../../config/alert-rules.yml`](../../config/alert-rules.yml).

## Step 8 — rotate / revoke / tear down

Token rotation by accessor, revoking tokens, deleting the policy and the dev-server teardown are
all in [`../../rotate-revoke.md`](../../rotate-revoke.md):

```bash
# Quick version: revoke the scrape token, delete the policy, stop the dev server.
vault token revoke "$SCRAPE_TOKEN"
vault policy delete metrics-reader
rm -f /tmp/vault-metrics-token
unset SCRAPE_TOKEN
# Then press Ctrl+C in Terminal 1 to discard the in-memory dev server.
```

## What just happened

- **Short TTLs and a named token:** the scrape token lived for 1 hour with a 24-hour cap and a
  `display_name` (`prometheus-scrape`) so it is easy to spot in `vault list auth/token/accessors`
  and revoke by accessor. A leaked scrape token can only read metrics and health, not secrets.
- **Blast radius is "operational metadata":** the policy grants `sys/metrics` (`read`, `list`)
  and read-only `sys/health` / `sys/seal-status`. Metric names carry mount names, latency and
  counts — sensitive enough to protect, but never secret values or tokens.
- **Two formats, one endpoint:** `vault read sys/metrics` shows JSON; Prometheus asks for
  `format=prometheus`. Names differ only by `.` → `_`.
- **Retention is a server setting:** on a real server, `prometheus_retention_time` in the
  `telemetry` stanza controls how many seconds of samples are kept in memory; the scrape interval
  must be shorter than that window. `disable_hostname = true` keeps metric names identical on
  every node.
- **Active node only:** on a multi-node cluster only the active node serves `/v1/sys/metrics` by
  default; standby nodes redirect (Community) or ignore the request. Either scrape the active
  node through a load balancer or read `README.md` for `unauthenticated_metrics_access`.
