# Rotate, revoke and tear down — Vault monitoring integration

This page covers lifecycle for the monitoring setup: rotating and revoking the Prometheus scrape token, removing the policy, closing any unauthenticated metrics access, and verifying that nothing is left behind. Export the operator connection settings first:

```bash
export VAULT_ADDR="https://<VAULT_ADDR>"
export VAULT_TOKEN="<OPERATOR_TOKEN>"
```

The scrape token itself lives in a file on the Prometheus host (placeholder `/etc/prometheus/vault-token`, mode `0600`). Never echo it, log it or commit it. Nothing below prints secret values.

## 1. Rotate the scrape token

Use a new token with the same least-privilege policy, swap the file, reload Prometheus, then revoke the old token. Prometheus keeps serving scrapes throughout because the old token stays valid until you revoke it.

```bash
# 1. Mint the replacement token (periodic, 24h renew cycle)
vault token create -policy=metrics-scraper -period=24h -display-name=prometheus-scraper
# Record the new token as <NEW_SCRAPE_TOKEN> and its accessor as <NEW_SCRAPE_ACCESSOR>.

# 2. On the Prometheus host, replace the token file atomically and keep it private
umask 077
printf '%s' "<NEW_SCRAPE_TOKEN>" > /etc/prometheus/vault-token.new
chmod 600 /etc/prometheus/vault-token.new
mv /etc/prometheus/vault-token.new /etc/prometheus/vault-token

# 3. Reload Prometheus so it re-reads bearer_token_file
curl -X POST http://127.0.0.1:9090/-/reload
# (or send SIGHUP to the Prometheus process)

# 4. Confirm the new token scrapes successfully, then revoke the old one
curl -s -o /dev/null -w '%{http_code}\n' \
  -H "X-Vault-Token: ${VAULT_TOKEN}" \
  "${VAULT_ADDR}/v1/sys/metrics?format=prometheus"
vault token revoke -accessor <OLD_SCRAPE_ACCESSOR>
```

If you prefer plain TTL tokens instead of periodic ones, create the replacement with `-ttl=24h` and repeat this section on your rotation schedule (for example every 12 hours, before the 24-hour TTL ends).

### If the scrape token leaked

```bash
vault token revoke -accessor <LEAKED_ACCESSOR>
# or, if you still have the token value:
vault token revoke "<LEAKED_TOKEN>"
```

Revoke first, then create the replacement. The leaked token could only read aggregate telemetry and health and renew itself — it could not read any secret — but revoke it immediately anyway and confirm no unexpected scrapes appear in your access or audit logs.

## 2. Renew or adjust token lifetime

- Periodic tokens renew themselves through `auth/token/renew-self` until they are revoked. No operator action is normally needed.
- An operator can renew a token manually (the caller needs permission on `auth/token/renew`):
  ```bash
  vault token renew -accessor <SCRAPE_ACCESSOR>
  ```
- Check remaining lifetime and period without printing the token:
  ```bash
  vault token lookup -accessor <SCRAPE_ACCESSOR>
  ```
- If the scrape token is a non-periodic `-ttl=24h` token and it was allowed to expire, Prometheus starts receiving `403`; mint a new token and repeat section 1.

## 3. Revoke tokens and list accessors

```bash
# Revoke one token by accessor (preferred: no token value needed)
vault token revoke -accessor <SCRAPE_ACCESSOR>

# Revoke by token value if you hold it
vault token revoke "<SCRAPE_TOKEN>"

# List accessors to find monitoring tokens you issued (metadata only)
vault list auth/token/accessors
```

To stop every token issued by a dedicated auth method mount (for example if monitoring logs in through AppRole), use `vault token revoke -mode path auth/<mount>`; this does not affect tokens from other mounts.

## 4. Remove the policy

```bash
vault policy delete metrics-scraper
```

Existing tokens keep the capabilities they were minted with until they expire or are revoked, so revoke the scrape token (section 3) **before** deleting the policy.

## 5. Disable or remove monitoring resources

```bash
# Prometheus host: stop scraping Vault
#  - remove the `vault` and `vault-health` jobs from prometheus.yml
#  - remove vault-alert-rules.yml from rule_files (or delete the file)
#  - delete the token file
rm -f /etc/prometheus/vault-token
curl -X POST http://127.0.0.1:9090/-/reload

# Grafana: delete the "Vault Telemetry" dashboard (uid vault-telemetry)
```

On the Vault side, confirm metrics are not exposed without authentication. In the Vault server config, `unauthenticated_metrics_access` must be `false` (or the block omitted, since `false` is the default) inside `listener "tcp" { telemetry { ... } }`. If it was ever set to `true`, change it back to `false` and restart Vault:

```bash
# Vault server config snippet to keep:
# listener "tcp" {
#   ...
#   telemetry {
#     unauthenticated_metrics_access = false
#   }
# }
# then restart the vault service on that node
```

To stop exposing Prometheus metrics entirely, set `prometheus_retention_time = "0"` in the `telemetry` stanza and restart Vault.

## 6. Verify removal

```bash
# Without a token, the metrics endpoint must be refused (expect 403)
curl -s -o /dev/null -w '%{http_code}\n' "${VAULT_ADDR}/v1/sys/metrics?format=prometheus"

# The policy is gone
vault policy list | grep -x metrics-scraper || echo "metrics-scraper removed"

# The revoked token no longer resolves
vault token lookup -accessor <SCRAPE_ACCESSOR>
# Expect: Code 403 / token not found

# Prometheus (if you kept it running without the Vault jobs)
curl -s 'http://127.0.0.1:9090/api/v1/targets' | jq -r '.data.activeTargets[].labels.job' | sort -u
# Expect: no "vault" or "vault-health" job
```

A temporary scrape failure (`VaultMetricsScrapeDown`) may fire while you rotate or remove the job; silence or clear it once the new token or the removed job is confirmed.

## 7. Emergency checklist

| Situation | Immediate steps |
| --- | --- |
| Scrape token leaked | `vault token revoke -accessor <ACCESSOR>`, mint a replacement with `metrics-scraper`, update the token file and reload Prometheus. Review who could reach the metrics endpoint while the token was valid. |
| Metrics endpoint accidentally opened without auth | Set `unauthenticated_metrics_access = false` inside `listener "tcp" { telemetry { ... } }`, restart Vault, then verify an unauthenticated request returns `403`. |
| Token file readable by other users | `chmod 600 /etc/prometheus/vault-token` (owned by the Prometheus user), then rotate the token because the old one may have been read. |
| Prometheus stopped scraping Vault | Check `up{job="vault"}` and Status → Targets; re-mint or rotate the token if it expired, confirm TLS `ca_file` is current, and confirm the target is the active node. |
| `VaultAuditLogFailure` firing | Audit logging is failing and Vault blocks requests when every audit device fails; fix the audit device or its sink immediately (see [../../operations/audit/README.md](../../operations/audit/README.md)). |
| Alert floods after threshold change | The lease and token thresholds are placeholders; tune them from your baseline in `config/vault-alert-rules.yml` and reload Prometheus. |
