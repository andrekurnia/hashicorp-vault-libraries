# telemetry — operational metrics, scraping and alerting for Vault

**Edition:** Vault Community Edition (OSS) · **Minimum Vault version:** 1.15+ (the `/v1/sys/metrics`
endpoint, the `telemetry` stanza and the metric names used here exist on 1.10+; confirm metric
names against the metric reference for your exact version).

`operations/telemetry/` covers how to expose Vault's operational metrics — seal state, request
latency, lease count, token count, audit failures — to a monitoring stack (Prometheus is the
worked example), and how to alert on them. It also explains what telemetry does **not** contain:
no secret values, no token values, no request bodies.

## What it is

Vault exposes two different sources of operational data:

1. **A pull endpoint, `GET /v1/sys/metrics`** — returns the metrics Vault has accumulated in
   memory. Default format is JSON; `?format=prometheus` (or an `Accept: prometheus/telemetry`
   header) returns Prometheus text exposition format. This is what a Prometheus scrape job reads.
2. **A push model, the server `telemetry { ... }` stanza** — forwards the same metric stream to
   Statsite, StatsD, DogStatsD or Grafana Cloud (and the Prometheus in-memory retention window is
   configured here too).

On top of metrics there are **status endpoints** that are cheap to poll and answer "is this node
healthy?": `GET /v1/sys/health` and `GET /v1/sys/seal-status`.

| Signal | Source | Why you watch it |
|---|---|---|
| Seal state | `vault.core.unsealed`, `sys/seal-status`, `sys/health` | A sealed node serves no requests; a sealed standby cannot take over. |
| Active node | `vault.core.active`, `sys/health` HTTP 200 vs 429 | Losing the active node without a healthy standby means an outage. |
| Request latency | `vault.core.handle_request`, `vault.core.handle_login_request`, `vault.route.read.*` | Slowdowns from storage, audit devices or plugin backends show up here first. |
| Lease count | `vault.expire.num_leases` | Number of leases eligible for expiry; growth means leaked or long-TTL credentials. |
| Token count | `vault.token.count` (+ `by_auth`, `by_policy`) | Token sprawl; Vault refreshes token-count gauges on its usage gauge period (default every 10 minutes). |
| Audit failures | `vault.audit.log_request_failure` | If an audit device cannot write, requests fail; alert immediately. |

## When to use it / When NOT to use it

**When to use it**

- You are standing up monitoring for a Vault cluster and need the scrape config, token policy and
  alert rules.
- You want to alert on sealed nodes, missing active node, latency spikes, lease/token growth or
  audit device failures.
- You are deciding between Prometheus pull (`/v1/sys/metrics`) and StatsD/Statsite push.

**When NOT to use it**

- You are auditing *who did what* — that is audit devices, see
  [`../audit/README.md`](../audit/README.md) and
  [`../../use-cases/common/C1.11-audit-devices-file-and-second.md`](../../use-cases/common/C1.11-audit-devices-file-and-second.md).
- You want a full Grafana dashboard or end-to-end monitoring stack — see
  [`../../integrations/monitoring/README.md`](../../integrations/monitoring/README.md) and
  [`../../use-cases/mid/M1.14-prometheus-grafana-telemetry.md`](../../use-cases/mid/M1.14-prometheus-grafana-telemetry.md).
- The cluster is sealed or has no active node — metrics are not the right tool for recovery; use
  [`../runbooks/README.md`](../runbooks/README.md).

## How it works

```
        ┌──────────────────────────────────────────────────────────────┐
        │ Vault node (active)                                          │
        │                                                              │
        │  requests ──► core / router / expiration / token stores      │
        │                    │                                         │
        │                    ▼                                         │
        │            in-memory metrics registry  ◄── telemetry { }     │
        │                    │                         stanza          │
        └────────────────────┼─────────────────────────────┬───────────┘
                             │ GET /v1/sys/metrics         │ UDP/TCP push
                             │ ?format=prometheus          │ (Statsite / StatsD)
                             ▼                             ▼
                 ┌──────────────────────┐        ┌────────────────────┐
                 │ Prometheus scrape    │        │ StatsD / Statsite  │
                 │ job (bearer token)   │        │ aggregator         │
                 └─────────┬────────────┘        └─────────┬──────────┘
                           ▼                               ▼
                 alert rules → Alertmanager          dashboards / TSDB
```

Request flow for scrape:

1. Prometheus sends `GET /v1/sys/metrics?format=prometheus` with
   `Authorization: Bearer <scrape token>`.
2. Vault authenticates the token, checks the policy (`sys/metrics` `read` + `list`) and returns
   whatever metrics were registered in memory — the **active node only** responds.
3. Metrics never carry secret data: they are counters, gauges, timers and histograms (e.g.
   `vault.core.handle_request` latency in milliseconds, `vault.expire.num_leases` count). Secret
   *values*, token values and request bodies are never emitted. Treat metrics as sensitive
   operational metadata anyway (mount names appear in metric names such as
   `vault.route.read.{MOUNTPOINT}`, and token/lease counts reveal usage shape), not as public data.

Key behaviours verified against the official docs:

- **Prometheus retention** is configured by `telemetry { prometheus_retention_time = "30s" }`
  (default `"24h"`; `0` disables Prometheus telemetry). It is the window of samples kept in memory
  and returned on a scrape; the scrape interval must be shorter than it or samples are lost.
- **`disable_hostname = true`** strips the hostname prefix from metric names so all nodes emit
  identical names. The docs recommend enabling it. Without it, scraped names look like
  `vault_<hostname>_core_unsealed`, which breaks shared dashboards and alert rules.
- **Standby nodes** do not serve `/v1/sys/metrics` by default (the Community edition redirects to
  the leader). Add `telemetry { unauthenticated_metrics_access = true }` inside the `listener "tcp"`
  block if you want each standby to answer with its own metrics without a token. The walkthrough
  below keeps the default authenticated model and scopes the scrape to the active node.
- **The endpoint is a restricted system endpoint** and, per the telemetry configuration docs,
  a token needs `capabilities = ["read", "list"]` on `sys/metrics`.

## Prerequisites

- **Edition:** Vault OSS (Community). Nothing on this page requires Enterprise.
- **Vault CLI / server 1.15+** for the walkthrough (the endpoint and metric names work on 1.10+).
- **Dev server is enough** to run the walkthrough: `vault server -dev` exposes `/v1/sys/metrics`
  on `http://127.0.0.1:8200` in memory. It is **in-memory, local development only**.
- Optional for production: Prometheus + Alertmanager. The config files in
  [`config/`](config) are plain YAML you can drop into an existing Prometheus installation.
- Tools used in the walkthrough: `vault`, `curl`, and optionally `jq` for JSON shaping.

## Step-by-step walkthrough

Full runnable version with explanations: [`examples/basic/README.md`](examples/basic/README.md).
Policies: [`policies/metrics-reader.hcl`](policies/metrics-reader.hcl). Config artefacts:
[`config/telemetry-stanza.hcl`](config/telemetry-stanza.hcl),
[`config/prometheus-scrape.yml`](config/prometheus-scrape.yml),
[`config/alert-rules.yml`](config/alert-rules.yml).

1. **Start a dev server** (in-memory, local development only) and export its address and root
   token:

   ```bash
   export VAULT_ADDR="http://127.0.0.1:8200"
   export VAULT_TOKEN="<ROOT_TOKEN>"
   ```

2. **Write the metrics-reader policy** and create a short-lived scrape token (explicit TTLs):

   ```bash
   vault policy write metrics-reader ./policies/metrics-reader.hcl
   vault token create -policy=metrics-reader -ttl=1h -max-ttl=24h -display-name=prometheus-scrape -field=token > /tmp/vault-metrics-token
   ```

   On a real cluster prefer `-period=1h` (renewable up to `-max-ttl=24h`) or re-issue the token on
   a schedule and revoke the old one by accessor. A token with only `metrics-reader` cannot read
   any secret; if it leaks the blast radius is "someone can scrape latency and count metrics".

3. **Read the metrics with the CLI** (JSON by default, status/metadata only):

   ```bash
   VAULT_TOKEN="$(cat /tmp/vault-metrics-token)" vault read sys/metrics
   ```

4. **Scrape it the way Prometheus does** — Prometheus format over HTTP with the bearer token:

   ```bash
   curl -sS -H "Authorization: Bearer $(cat /tmp/vault-metrics-token)" \
     "$VAULT_ADDR/v1/sys/metrics?format=prometheus" | grep -E '^vault_(core_unsealed|core_active|expire_num_leases|token_count)'
   ```

   Expect lines shaped like `vault_core_unsealed 1`, `vault_core_active 1`,
   `vault_expire_num_leases 0`. Metric names are the documented dotted names
   (`vault.core.unsealed`) with `.` replaced by `_` in Prometheus exposition format.

5. **Poll the status endpoints** the same token is allowed to read:

   ```bash
   vault read sys/health        # cluster_id, version, sealed=false, initialized=true
   vault read sys/seal-status   # initialized=true, sealed=false, n, t, progress, version
   ```

6. **Drop the production config into place**: the `telemetry { ... }` and `listener "tcp" { telemetry { ... } }`
   stanzas from [`config/telemetry-stanza.hcl`](config/telemetry-stanza.hcl), the scrape job from
   [`config/prometheus-scrape.yml`](config/prometheus-scrape.yml) and the rules from
   [`config/alert-rules.yml`](config/alert-rules.yml). Then validate the rules with
   `promtool check rules alert-rules.yml` in your Prometheus environment.

## Verification

Read-only checks, safe to run against any cluster or the dev server:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"   # or https://<VAULT_ADDR>
bash ./verify.sh
```

What `verify.sh` prints (all `[OK]` / `[FAIL]`, no secret values):

| Check | Expected output |
|---|---|
| Dev/current token lookup | `policies` line includes `metrics-reader` (or `root` on the dev server); TTL fields shown |
| Policy exists | `[OK] policy metrics-reader exists` |
| `vault read sys/health` | `sealed=false`, `initialized=true`, a `version` |
| `vault read sys/seal-status` | `sealed=false`, `initialized=true` |
| `/v1/sys/metrics?format=prometheus` | at least one `vault_core_unsealed`, `vault_core_active`, `vault_expire_num_leases` or `vault_token_count` line |
| Capability probe | `sys/metrics` → `[read list]` for a metrics-reader token, `[deny]` for other mounts |

Manual one-liners behind those checks:

```bash
vault read sys/health | grep -E 'sealed|initialized|version'
vault read sys/seal-status | grep -E 'sealed|initialized|progress'
vault token capabilities sys/metrics
curl -sS -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $VAULT_TOKEN" "$VAULT_ADDR/v1/sys/metrics?format=prometheus"
```

The last command returns `200` for a token holding `metrics-reader` (or `root`), `403` for a token
without it, and a timeout/redirect on a standby node without `unauthenticated_metrics_access`.

## Rotation and revocation

Summary — full commands in [`rotate-revoke.md`](rotate-revoke.md):

- **Scrape token:** re-issue `vault token create -policy=metrics-reader -ttl=1h -max-ttl=24h`,
  update the Prometheus `bearer_token_file`, then revoke the old token by accessor
  (`vault token revoke -accessor "<ACCESSOR>"`). Rotate on a schedule (e.g. every 24h) and
  immediately if the token file was exposed.
- **Policy changes:** `vault policy write metrics-reader ./policies/metrics-reader.hcl` replaces the
  policy in place; existing tokens pick up the new definition on their next request.
- **Retire:** delete the policy (`vault policy delete metrics-reader`) after revoking every token
  bound to it; remove `unauthenticated_metrics_access` from the listener if you enabled it.
- **TLS certificates** on the scrape endpoint rotate independently of Vault tokens; see
  [`../hardening/rotate-revoke.md`](../hardening/rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `vault read sys/metrics` returns `permission denied` | Token lacks `read` + `list` on `sys/metrics` | Attach `metrics-reader` (or write a policy with `capabilities = ["read", "list"]` on `sys/metrics`). |
| `curl` to `/v1/sys/metrics` returns `403` | Missing/expired bearer token, or token not allowed `sys/metrics` | Check `vault token lookup "<TOKEN>"`; re-issue the scrape token. |
| Scrape of a standby node times out or returns a redirect | Only the active node serves `/v1/sys/metrics`; Community standbys redirect to the leader | Scrape via a load balancer in front of the active node, or enable `unauthenticated_metrics_access = true` in the listener `telemetry` block so standbys answer with their own metrics. |
| Prometheus shows series with a hostname in the name | `disable_hostname` not set (default `false`) | Set `telemetry { disable_hostname = true }` in `vault.hcl` and reload/restart Vault. |
| Alerts say `vault_core_unsealed` is missing for a node | Sealed nodes do not export metrics | Alert on `up{job="vault"} == 0` and poll `sys/health` / `sys/seal-status`, which answer even when sealed; see [`../runbooks/config/runbooks/seal-unseal.md`](../runbooks/config/runbooks/seal-unseal.md). |
| Metrics stop updating between scrapes | `prometheus_retention_time` shorter than the scrape interval (or `0`) | Keep retention at least 2× the scrape interval, e.g. `"60s"` for a `30s` scrape. |
| `token_count` looks stale after issuing tokens | Token count gauge is refreshed on the usage gauge period (default ~10 minutes) | Wait one period or use `vault.token.count.by_auth` alongside; do not alert on sub-minute spikes. |
| Alert rules fail `promtool check rules` | Metric names or labels differ in your Vault version | Check the raw scrape output for the exact name (e.g. `curl ... | grep vault_expire`) and update `expr`. |

## Security notes

- **Least privilege:** the scraper token gets `sys/metrics` (`read`, `list`) plus read-only
  `sys/health` and `sys/seal-status`. It has no access to secrets, mounts, policies or tokens.
- **Short TTLs:** scrape tokens are issued with `-ttl=1h -max-ttl=24h`; renew or re-issue and
  revoke the old token by accessor. A long-lived root token in a Prometheus config file is the
  most common anti-pattern here.
- **Prefer authenticated scrapes.** `unauthenticated_metrics_access = true` is convenient for
  standby nodes but exposes metric names and mount labels to anyone who can reach the listener;
  only enable it behind a network boundary you control.
- **Metrics are metadata, not secrets.** Telemetry never contains secret values or token values.
  It does reveal operational shape (mount names, lease and token counts, request timing) — treat
  the endpoint and the Prometheus TSDB with the same care as other internal monitoring data.
- **Restricted endpoint:** `/sys/metrics` is a system endpoint and only the active node answers
  by default; lock the scrape path down to your monitoring host with network policy/firewall.
- **Enterprise:** multi-tenant isolation changes which metrics a client can see; that is out of
  scope here, see [`../enterprise/namespaces/README.md`](../enterprise/namespaces/README.md).

## Related

- [`examples/basic/README.md`](examples/basic/README.md) — runnable dev-server walkthrough.
- [`verify.sh`](verify.sh) — read-only verification for this topic.
- [`rotate-revoke.md`](rotate-revoke.md) — token rotation, revocation and teardown.
- [`policies/metrics-reader.hcl`](policies/metrics-reader.hcl) — scrape/health token policy.
- [`config/telemetry-stanza.hcl`](config/telemetry-stanza.hcl) — server and listener `telemetry` stanzas.
- [`config/prometheus-scrape.yml`](config/prometheus-scrape.yml) and
  [`config/alert-rules.yml`](config/alert-rules.yml) — Prometheus job and alert rules.
- [`../hardening/README.md`](../hardening/README.md) — TLS listener, audit devices and token hygiene.
- [`../audit/README.md`](../audit/README.md) — audit trail (different from metrics).
- [`../runbooks/README.md`](../runbooks/README.md) — what to do when an alert fires.
- [`../quotas/README.md`](../quotas/README.md) — rate limiting when a client misbehaves.
- [`../../integrations/monitoring/README.md`](../../integrations/monitoring/README.md) — full monitoring integration.
- [`../../use-cases/mid/M1.14-prometheus-grafana-telemetry.md`](../../use-cases/mid/M1.14-prometheus-grafana-telemetry.md) — use case: Prometheus + Grafana.
- [`../../vault-core/README.md`](../../vault-core/README.md) — `vault.hcl` anatomy and core concepts.
