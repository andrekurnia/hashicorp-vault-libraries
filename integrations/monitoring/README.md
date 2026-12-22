# Monitoring integration — Vault telemetry to Prometheus and Grafana

**Edition:** Vault OSS and Vault Enterprise · **Minimum Vault version:** any supported release (the `telemetry` stanza, `prometheus_retention_time`, the Prometheus format on `GET /v1/sys/metrics` and `unauthenticated_metrics_access` are long-standing features; the metric names used here exist in current 1.x releases). **Prometheus:** 2.x · **Grafana:** 9+ for the dashboard JSON schema used in `config/grafana-dashboard.json`.

## What it is

This folder shows how to get Vault's operational numbers into a standard Prometheus + Grafana stack:

- Vault exposes aggregated telemetry as Prometheus text at `GET /v1/sys/metrics?format=prometheus` on the **active node**.
- Prometheus scrapes that endpoint with a dedicated, least-privilege Vault token (`policies/metrics-scraper.hcl`).
- Prometheus evaluates alerting rules (`config/vault-alert-rules.yml`) for sealed nodes, loss of the active node, 5xx responses, audit failures and runaway lease/token counts.
- Grafana renders the same series from the dashboard JSON in `config/grafana-dashboard.json`.

**Telemetry never contains secret values.** It is a set of counters, gauges and timings about Vault's own operation (requests, leases, tokens, audit device health). If you need a record of *who* accessed *which* path, that is an audit device's job, and audit logs store request data with HMAC keys rather than plaintext values — see [../../operations/audit/README.md](../../operations/audit/README.md).

| File | Purpose |
| --- | --- |
| `policies/metrics-scraper.hcl` | Vault policy for the scrape token: read/list `sys/metrics`, read `sys/health`, renew self. |
| `config/vault-telemetry.hcl` | Vault server telemetry stanza plus listener telemetry settings to merge into your server config. |
| `config/prometheus.yml` | Prometheus scrape jobs for `/v1/sys/metrics?format=prometheus` and `/v1/sys/health` using `bearer_token_file` over TLS. |
| `config/vault-alert-rules.yml` | Prometheus alerting rules on real Vault metric names with placeholder thresholds. |
| `config/grafana-dashboard.json` | Importable Grafana dashboard with five panels and a Prometheus datasource variable. |
| `examples/basic/README.md` | Ordered lab walkthrough against `vault server -dev` and a local Prometheus/Grafana. |
| `verify.sh` | Read-only checks: seal state, policy content, token metadata and an authenticated metrics scrape. |
| `rotate-revoke.md` | Rotate and revoke the scrape token, delete the policy, disable metrics access, verify removal. |

## When to use it

- You already run Prometheus and (optionally) Grafana and want Vault dashboards and alerts alongside the rest of your platform.
- You need to know quickly when a Vault node is sealed, no node is active, the API is returning 5xx errors, audit logging is failing, or lease/token counts are growing unexpectedly.
- You want a **separate, short-lived, read-only credential** for monitoring that cannot read a single secret.
- You want to keep metrics authenticated (the default) instead of opening an unauthenticated endpoint.

## When NOT to use it

- **Your monitoring stack is not Prometheus-compatible.** Vault also supports StatsD and DogStatsD telemetry and other backends; this folder does not cover them.
- **You are on HCP Vault Dedicated and only need the managed pipeline.** HCP can stream metrics to targets such as Grafana, Datadog, CloudWatch and Splunk directly from the portal; use this folder's scrape approach when you run your own Prometheus and the cluster exposes `/sys/metrics`. See [../hcp-vault/README.md](../hcp-vault/README.md).
- **You are looking for an access log or SIEM feed.** Telemetry does not record individual secret reads; use audit devices ([../../operations/audit/README.md](../../operations/audit/README.md)).
- **You need per-tenant or per-mount cost breakdowns.** Vault telemetry is cluster-level; it does not break usage down that way.
- **You want to run with `unauthenticated_metrics_access = true` on an internet-facing listener.** Do not; keep the default `false` and use a token.

## How it works

```text
   +---------------------------+     GET /v1/sys/metrics?format=prometheus      +-------------------+
   |  Vault active node        | <-------- Authorization: Bearer <token> ------- |  Prometheus        |
   |  telemetry { ... }        |        TLS with ca_file, every 30s             |  scrape job vault  |
   |  listener "tcp" {         | -------- Prometheus text exposition ----------> |  rule_files:       |
   |    telemetry { ... }      |                                                |   vault-alert-rules|
   |  }                        |     GET /v1/sys/health (read-only probe)       |  }                 |
   +---------------------------+ <--------------------------------------------- +---------+---------+
                 ^                                                                          |
                 | token = read/list sys/metrics, read sys/health,                            | queries
                 | update auth/token/renew-self                                               v
   +---------------------------+                                                   +-------------------+
   |  Vault operator           |  vault token create -policy=metrics-scraper ...   |  Grafana           |
   |  (one-time setup)         |  writes token to /etc/prometheus/vault-token      |  vault-telemetry   |
   +---------------------------+                                                   +-------------------+
```

### Vault side: telemetry settings

`config/vault-telemetry.hcl` contains two blocks to merge into your Vault server config:

- **`telemetry { prometheus_retention_time = "30s" disable_hostname = true }`** — keeps 30 seconds of samples in memory for Prometheus to scrape. The default retention is `24h`; `"0"` disables the Prometheus endpoint. Keep the retention window longer than the Prometheus scrape interval so every scrape finds fresh samples. `disable_hostname = true` drops the hostname label so replaced nodes do not create new time series; label the target in `prometheus.yml` instead.
- **`listener "tcp" { telemetry { unauthenticated_metrics_access = false } }`** — the setting lives inside a `telemetry` sub-block of the listener, not at the top level. `false` (the default) requires a token with `read` and `list` on `sys/metrics`, which is what this folder does. Setting it to `true` lets anyone who can reach the listener read the metrics with no token; use that only on an isolated lab listener.

The endpoint is served on the **active node** of an HA cluster; a standby node redirects or does not serve it. With `disable_hostname = true`, a single Prometheus target pointed at the active node's address (or at a load balancer that forwards to the active node) is enough; if you scrape every node, use Prometheus relabelling or accept that only the active target's series are populated.

### Token requirements

- The scrape token needs **read and list on `sys/metrics`** (Vault's telemetry documentation lists both). It also gets `read` on `sys/health` for liveness probes and `update` on `auth/token/renew-self` so it can renew itself.
- The policy contains no wildcard, no `sudo` and no access to `secret/`, `sys/policies`, `sys/mounts` or audit paths.
- For long-running Prometheus, create the token as a **periodic token** (`vault token create -policy=metrics-scraper -period=24h -display-name=prometheus-scraper`) so it can renew itself indefinitely without a fixed end date. Creating a periodic token requires the `sudo` capability on `auth/token/create`; the operator's setup token normally has it, and `metrics-scraper` deliberately does not. If you prefer not to use periodic tokens, create a plain token with `-ttl=24h` and rotate it on a schedule (see [`rotate-revoke.md`](rotate-revoke.md)).

### Metric names used here

Only metric names that Vault actually exposes are used in the alert rules and the dashboard:

| Metric | Type | Meaning |
| --- | --- | --- |
| `vault_core_unsealed` | gauge | `1` when the node is unsealed, `0` when sealed. |
| `vault_core_active` | gauge | `1` on the active node, `0` on standby nodes. |
| `vault_token_count` | gauge | Number of valid tokens; refreshed about every 10 minutes. |
| `vault_expire_num_leases` | gauge | Number of tracked leases. |
| `vault_expire_num_irrevocable_leases` | gauge | Leases that cannot be revoked. |
| `vault_core_response_status_code` | counter | API responses by `code` (e.g. `4xx`, `5xx`) and `type` labels. |
| `vault_audit_log_request_failure` | counter | Audit log requests that failed. |
| `vault_audit_log_response_failure` | counter | Audit log responses that failed. |
| `vault_core_in_flight_requests` | gauge | Requests currently being processed. |
| `vault_core_handle_request` | summary | Request handling timings. |
| `vault_core_leadership_lost` | counter | Times this node lost leadership. |

Two names you may see in blog posts **do not exist** in Vault telemetry and are not used here: `vault_lease_count` (use `vault_expire_num_leases`) and `vault_core_ha_active` (use `vault_core_active`). Summary metrics expose `_count` and `_sum` series rather than a bare name in Prometheus output.

### Prometheus side

`config/prometheus.yml` defines:

- `job_name: vault` with `metrics_path: /v1/sys/metrics`, `params: { format: ["prometheus"] }`, `scheme: https`, `bearer_token_file: /etc/prometheus/vault-token`, `tls_config: { ca_file: /etc/prometheus/certs/vault-ca.pem }` and `static_configs` targets such as `<VAULT_SERVER>:8200`. Replace the CA file with your system trust store when the listener uses a publicly trusted certificate.
- An optional `job_name: vault-health` that probes `/v1/sys/health` with the same token. `/v1/sys/health` answers `200` only for an active, unsealed node (standby `429`, sealed `472`, uninitialised `473`); Prometheus records any non-2xx answer as `up == 0`, so alert on all targets being down rather than one standby target.
- `rule_files` pointing at `/etc/prometheus/vault-alert-rules.yml`.

`config/vault-alert-rules.yml` ships seven rules: `VaultSealed` (`vault_core_unsealed == 0`), `VaultNoActiveNode` (`sum(vault_core_active) == 0`), `VaultServerErrorResponses` (`sum(rate(vault_core_response_status_code{type="5xx"}[5m])) > 0`), `VaultAuditLogFailure` (`sum(rate(vault_audit_log_request_failure[5m])) > 0`), `VaultLeaseCountHigh`, `VaultTokenCountHigh` and `VaultMetricsScrapeDown` (`up{job="vault"} == 0`). The lease and token thresholds are clearly marked placeholders — set them from your own baseline.

### Grafana side

`config/grafana-dashboard.json` is a minimal, importable dashboard (schema version 39, suitable for Grafana 9 and later). It declares a `DS_PROMETHEUS` datasource variable so you pick your Prometheus instance at import time, and five panels: unsealed status (`min(vault_core_unsealed)`), active nodes (`sum(vault_core_active)`), token count (`sum(vault_token_count)`), lease count (`sum(vault_expire_num_leases)`) and API error responses (`rate(vault_core_response_status_code{...}[5m])` split by `4xx`/`5xx`).

## Prerequisites

- Vault server with the telemetry settings from `config/vault-telemetry.hcl` merged into its config (the dev server already exposes `/v1/sys/metrics` — useful for a smoke test).
- `vault` CLI on `PATH` and an operator token allowed to create policies and tokens (for example a root token in a lab — see the walkthrough warning).
- Prometheus 2.x able to reach the Vault listener on port 8200 over HTTPS; Grafana 9+ if you want the dashboard.
- A directory for the scrape token on the Prometheus host (for example `/etc/prometheus/vault-token`, mode `0600`, owned by the Prometheus user). The path is a placeholder; adjust it in `prometheus.yml` if you use another location.
- Alertmanager if you want notifications from the alert rules; Prometheus alone will only show alerts as firing.

## Step-by-step walkthrough

The complete ordered commands are in [`examples/basic/README.md`](examples/basic/README.md); the lab uses `vault server -dev` (**in-memory, local development only**). Summary:

1. **Start Vault** with the telemetry settings (or `vault server -dev` for a lab) and export `VAULT_ADDR` and `VAULT_TOKEN`.
2. **Upload the policy and mint the scrape token:**
   ```bash
   vault policy write metrics-scraper policies/metrics-scraper.hcl
   vault token create -policy=metrics-scraper -period=24h -display-name=prometheus-scraper
   ```
   Save the token into `/etc/prometheus/vault-token` (placeholder path) with mode `0600`. Never commit it or echo it into logs.
3. **Scrape once by hand** to confirm the token works:
   ```bash
   curl -s -o /dev/null -w '%{http_code}\n' \
     -H "X-Vault-Token: ${VAULT_TOKEN}" \
     "${VAULT_ADDR}/v1/sys/metrics?format=prometheus"
   ```
   Expect `200`; without a token a server with `unauthenticated_metrics_access = false` answers `403`.
4. **Point Prometheus at Vault** with `config/prometheus.yml`, copy `config/vault-alert-rules.yml` next to it, and reload Prometheus (`curl -X POST http://127.0.0.1:9090/-/reload` or `SIGHUP`).
5. **Import `config/grafana-dashboard.json`** in Grafana (Dashboards → Import → upload JSON → select the `DS_PROMETHEUS` datasource → Import).
6. **Verify** with [`verify.sh`](verify.sh) and by checking the `vault` target is `UP` in Prometheus.

## Verification

```bash
export VAULT_ADDR="https://<VAULT_ADDR>"
export VAULT_TOKEN="<OPERATOR_TOKEN>"

vault status
# Expect: Initialized true, Sealed false

vault policy read metrics-scraper
# Expect: only sys/metrics (read, list), sys/health (read) and auth/token/renew-self (update)

vault token lookup
# Expect: policies ["metrics-scraper"], renewable true, ttl / expire_time metadata

curl -s -o /dev/null -w '%{http_code}\n' \
  -H "X-Vault-Token: ${VAULT_TOKEN}" \
  "${VAULT_ADDR}/v1/sys/metrics?format=prometheus"
# Expect: 200

curl -s -H "X-Vault-Token: ${VAULT_TOKEN}" \
  "${VAULT_ADDR}/v1/sys/metrics?format=prometheus" | grep -c '^vault_core_unsealed'
# Expect: at least 1 (metric lines; these are numbers, not secret values)
```

Run the read-only script in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

It checks seal state, that `metrics-scraper` exists and contains only the intended paths, prints only token metadata, and performs an authenticated scrape that must return HTTP 200 with at least one `vault_core_unsealed` sample. On Prometheus, confirm `vault` appears under Status → Targets as `UP` and that `vault_core_unsealed` has a value of `1`.

## Rotation and revocation

Summary (full commands in [`rotate-revoke.md`](rotate-revoke.md)):

- **Rotate the scrape token:** create a new token from the same policy, write it to the Prometheus token file (mode `0600`), reload Prometheus, then revoke the old token by accessor (`vault token revoke -accessor <OLD_ACCESSOR>`).
- **Renew:** periodic tokens renew themselves via `auth/token/renew-self`; an operator can also run `vault token renew -accessor <ACCESSOR>`.
- **Revoke:** `vault token revoke -accessor <ACCESSOR>` or `vault token revoke "<TOKEN>"`; `vault list auth/token/accessors` lists accessors.
- **Remove the policy:** `vault policy delete metrics-scraper`.
- **Turn metrics access back to authenticated only:** keep `unauthenticated_metrics_access = false` in the listener telemetry block, or change `true` back to `false` and restart Vault if it was ever opened.
- **Stop monitoring:** remove the `vault` scrape job and rule file from Prometheus, delete the dashboard, and remove the token file.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Scrape returns `403` | Token missing, expired, revoked, or policy lacks `read` and `list` on `sys/metrics` | Check `vault token lookup -accessor <ACCESSOR>`; re-create the token from `metrics-scraper` and update the token file. |
| Scrape returns `404` or an empty body | `prometheus_retention_time = "0"` (disabled), or the request went to a standby node, or `format=prometheus` missing | Set a non-zero retention (for example `"30s"`) and restart Vault; scrape the active node; keep `params: format: ["prometheus"]`. |
| `x509: certificate signed by unknown authority` | `ca_file` does not match the listener certificate | Point `tls_config.ca_file` at the signing CA bundle, or use the system trust store for a publicly trusted certificate. |
| Target is `UP` but no Vault series appear | Prometheus cannot parse the body (wrong `metrics_path`/`params`) or is scraping a standby node | Confirm `metrics_path: /v1/sys/metrics` and `format: ["prometheus"]`; point the target at the active node. |
| `vault_core_unsealed` stays `0` | Node sealed, or the scrape hit a standby that reports no series | Unseal the active node; verify the active node is the target. |
| Lease or token alerts never fire although counts look high | `prometheus_retention_time` shorter than scrape interval, or threshold too high | Keep retention longer than the scrape interval; tune the placeholder thresholds in `vault-alert-rules.yml`. |
| `unauthenticated_metrics_access` change had no effect | Setting placed at top level instead of inside `listener "tcp" { telemetry { ... } }`, or Vault not restarted | Move the block under the listener's `telemetry` sub-block and restart Vault. |
| `vault token create -period=24h ...` returns `permission denied` | The caller's token lacks `sudo` on `auth/token/create` | Use an operator token that holds that capability, or create a plain `-ttl=24h` token and rotate it. |

## Security notes

- **Keep metrics authenticated.** Leave `unauthenticated_metrics_access = false` (the default). Setting it to `true` exposes cluster telemetry to anyone who can reach the listener and makes the token unnecessary.
- **One purpose, one token, one policy.** The scrape token can read metrics and health and renew itself — nothing else. It cannot read, write or list any secret path, and it holds no `sudo`, no wildcard and no `deny` rule.
- **Short-lived and renewable.** Prefer periodic tokens with a 24-hour period, or plain 24-hour tokens rotated on a schedule; never store the token in `prometheus.yml` itself. Keep the token file `0600` and readable only by the Prometheus service account.
- **TLS end to end.** Scrape over HTTPS with `tls_config.ca_file` (or the system trust store); do not disable certificate verification.
- **Telemetry is not a secret, but it is not public either.** Labels can reveal node names or mount paths; `disable_hostname = true` removes hostnames, and the scrape endpoint stays behind authentication.
- **Audit is a separate control.** Telemetry shows that audit logging is failing; it does not record individual secret access. Configure audit devices as described in [../../operations/audit/README.md](../../operations/audit/README.md).

## Related

- [Operations: telemetry](../../operations/telemetry/README.md)
- [Operations: audit devices](../../operations/audit/README.md)
- [Use case M1.14 — Prometheus and Grafana telemetry](../../use-cases/mid/M1.14-prometheus-grafana-telemetry.md)
- [Integrations: HCP Vault Dedicated](../hcp-vault/README.md)
- [Integrations: Consul storage backend](../consul/README.md)
- [Vault core — server configuration and tokens](../../vault-core/README.md)
