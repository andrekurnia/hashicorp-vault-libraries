# Basic walkthrough — Vault telemetry into Prometheus and Grafana

This walkthrough runs Vault, Prometheus and Grafana on one workstation:

1. start a **dev server** (`vault server -dev`, **in-memory, local development only** — never for production data);
2. upload the least-privilege `metrics-scraper` policy and mint a 24-hour periodic scrape token;
3. scrape `GET /v1/sys/metrics?format=prometheus` by hand with that token;
4. load the Prometheus scrape config and alert rules from `../../config/` and import the Grafana dashboard;
5. verify with `../../verify.sh`.

Nothing here changes a production cluster. The `telemetry` stanza in `../../config/vault-telemetry.hcl` is written for real server config files; the dev server already exposes `/v1/sys/metrics`, so you do not need to merge it to finish this lab. Do merge it into a real Vault config before pointing production Prometheus at Vault.

## Purpose

- Show that telemetry needs a **dedicated, read-only token**, not the root token.
- Show the exact endpoint, parameters and token requirements Prometheus uses.
- Show real Vault metric names in alert rules and a dashboard, and confirm the scrape works before you wire Prometheus.

## Prerequisites

- `vault` CLI, `curl`, `jq` (optional), `promtool` (optional, from the Prometheus distribution).
- Prometheus 2.x downloaded and runnable locally; Grafana 9+ optional.
- Two or three terminals: one for `vault server -dev`, one for Prometheus, one for commands.

## Step 1 — Start the in-memory dev server

In terminal 1:

```bash
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

> **In-memory, local development only.** The dev server holds everything in memory, starts unsealed, and prints a root token. Use it to practise the commands; do not put real secrets in it.

Keep terminal 1 running. Copy the root token it prints into `<ROOT_TOKEN>` below.

## Step 2 — Point the CLI at the dev server

In terminal 2:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status
```

Expect `Initialized true`, `Sealed false`, and a storage type of `inmem`. The dev server has no TLS listener, so plain `http://` is correct here; a real server uses `https://` (see `../../config/prometheus.yml`).

## Step 3 — Upload the metrics policy and mint a scrape token

Run from this directory (`examples/basic/`):

```bash
vault policy write metrics-scraper ../../policies/metrics-scraper.hcl
vault policy read metrics-scraper
```

Expect exactly three rules: `read` and `list` on `sys/metrics`, `read` on `sys/health`, and `update` on `auth/token/renew-self`. No wildcard, no `sudo`, no secret paths.

Create a periodic token that can renew itself every 24 hours:

```bash
vault token create -policy=metrics-scraper -period=24h -display-name=prometheus-scraper
```

The command prints the token once and its accessor. Record them as `<SCRAPE_TOKEN>` and `<SCRAPE_TOKEN_ACCESSOR>`; never paste the token into a file that is committed or world-readable.

Use the scrape token for the next steps:

```bash
export SCRAPE_TOKEN="<SCRAPE_TOKEN>"
```

## Step 4 — Scrape the metrics endpoint by hand

```bash
# Authenticated request with the scrape token: expect 200
curl -s -o /dev/null -w '%{http_code}\n' \
  -H "X-Vault-Token: ${SCRAPE_TOKEN}" \
  "${VAULT_ADDR}/v1/sys/metrics?format=prometheus"

# Count Vault metric lines (aggregated numbers, not secret values)
curl -s -H "X-Vault-Token: ${SCRAPE_TOKEN}" \
  "${VAULT_ADDR}/v1/sys/metrics?format=prometheus" | grep -c '^vault_core_unsealed'
```

Expect `200` and a count of at least `1`. The second command prints only a count; the metric lines themselves are gauges such as `vault_core_unsealed 1` and `vault_expire_num_leases 0`, which are not secret values.

Prove the endpoint is authenticated by default:

```bash
# No token: expect 403 when unauthenticated_metrics_access = false (the default)
curl -s -o /dev/null -w '%{http_code}\n' "${VAULT_ADDR}/v1/sys/metrics?format=prometheus"
```

Expect `403`. On a real server, `unauthenticated_metrics_access` lives in `listener "tcp" { telemetry { ... } }` (see `../../config/vault-telemetry.hcl`) and defaults to `false`. Keep it that way.

Check that the scrape token is confined to metrics — this should be refused:

```bash
VAULT_TOKEN="${SCRAPE_TOKEN}" vault policy list
# Expect: permission denied (metrics-scraper has no policy or mount access)
```

## Step 5 — Configure Prometheus

Copy `../../config/prometheus.yml` and `../../config/vault-alert-rules.yml` into your local Prometheus directory (for example `/etc/prometheus/` or `./prom-run/`). Two adjustments are needed **for this lab only**, because the dev server listens on plain HTTP on loopback:

- set `scheme: http` in the `vault` job and the target to `127.0.0.1:8200`;
- set `bearer_token_file` to a file containing `<SCRAPE_TOKEN>` (for example `./prom-run/vault-token`, created with `umask 077` and `chmod 600`), and remove the `tls_config` block;
- point `rule_files` at the path where you copied `vault-alert-rules.yml`.

For a real Vault server keep `scheme: https`, the `tls_config.ca_file` (or your system trust store for a publicly trusted certificate), the `<VAULT_SERVER>:8200` target and the `/etc/prometheus/vault-token` path as shipped.

Create the token file and check the configuration:

```bash
umask 077
printf '%s' "${SCRAPE_TOKEN}" > ./prom-run/vault-token
chmod 600 ./prom-run/vault-token

promtool check config ./prom-run/prometheus.yml
promtool check rules ./prom-run/vault-alert-rules.yml
```

Start Prometheus (terminal 3) and reload it if it was already running:

```bash
prometheus --config.file=./prom-run/prometheus.yml
# or, to reload a running Prometheus after an edit:
curl -X POST http://127.0.0.1:9090/-/reload
```

Open `http://127.0.0.1:9090/targets`: the `vault` job should be `UP`. In the expression browser, query `vault_core_unsealed` (expect `1`), `vault_core_active` (expect `1`) and `vault_expire_num_leases`.

## Step 6 — Import the Grafana dashboard (optional)

In Grafana: **Dashboards → Import → Upload dashboard JSON file**, choose `../../config/grafana-dashboard.json`, select your Prometheus datasource for the `DS_PROMETHEUS` variable, and click **Import**.

You should see five panels: Vault unsealed (`vault_core_unsealed`), Vault active nodes (`vault_core_active`), token count (`vault_token_count`), lease count (`vault_expire_num_leases`) and API error responses (`vault_core_response_status_code`). Token count refreshes about every 10 minutes inside Vault, so the line can look flat at first.

## Step 7 — See an alert fire and clear

With Prometheus running and the rules loaded, stop the dev server in terminal 1 (`Ctrl-C`). After roughly five minutes the `VaultMetricsScrapeDown` rule (`up{job="vault"} == 0`) fires and `VaultSealed` (`vault_core_unsealed == 0`) has no data to evaluate. Restart `vault server -dev` (a new root token is printed — export it again as `VAULT_TOKEN`), recreate the policy and scrape token from Step 3 if you want the scrape to succeed again, and the alert clears. This is the same signal production alerting uses when Vault becomes unreachable.

## Step 8 — Verify

Run the read-only script with an operator token that can read policies (in the lab, the root token from Step 1):

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) checks, without printing any token or secret value:

- Vault is initialised and unsealed;
- policy `metrics-scraper` exists and contains only the intended paths, with no `sudo` or wildcard;
- your current token's policies, TTL and renewability (metadata only);
- an authenticated scrape of `/v1/sys/metrics?format=prometheus` returns HTTP 200 and contains at least one `vault_core_unsealed` sample.

Then check Prometheus: `http://127.0.0.1:9090/targets` shows `vault` as `UP`, and `http://127.0.0.1:9090/rules` lists the seven Vault alert rules.

## Step 9 — Rotate, revoke and tear down

Full procedures are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For this lab:

```bash
# Switch back to the operator token
export VAULT_TOKEN="<ROOT_TOKEN>"

# Revoke the scrape token by accessor
vault token revoke -accessor <SCRAPE_TOKEN_ACCESSOR>

# Remove the policy
vault policy delete metrics-scraper
```

Then stop Prometheus and Grafana (`Ctrl-C`), remove the local token file (`rm -f ./prom-run/vault-token`), delete the imported dashboard if you no longer need it, and stop the dev server in terminal 1 (`Ctrl-C`) — the in-memory data is discarded. Verify the token is gone: `VAULT_TOKEN="${SCRAPE_TOKEN}" vault token lookup` should fail with `permission denied` or `Code 403`.

## What just happened

- Vault's telemetry endpoint answered on the active node with **Prometheus text**: counters and gauges about Vault itself, never secret values.
- The scrape used a dedicated token with `metrics-scraper` only: `read`/`list` on `sys/metrics`, `read` on `sys/health`, `update` on `auth/token/renew-self`. It was refused when it tried to list policies.
- The token was created as a **24-hour periodic token**, so the Prometheus server can keep it alive through self-renewal without anyone holding a long-lived static credential; it was revoked by accessor when no longer needed.
- Without a token the endpoint answered `403`, because `unauthenticated_metrics_access` stays `false` inside the listener's `telemetry` sub-block.
- Prometheus scraped `/v1/sys/metrics?format=prometheus` with `bearer_token_file` and evaluated alert rules on real metric names (`vault_core_unsealed`, `vault_core_active`, `vault_core_response_status_code`, `vault_audit_log_request_failure`, `vault_expire_num_leases`, `vault_token_count`); Grafana rendered the same series.
- In production, merge the `telemetry` stanza from `../../config/vault-telemetry.hcl` into the Vault server config, use HTTPS with `tls_config.ca_file` or the system trust store, and keep the token file mode `0600`.
