# quotas — rate-limit quotas (RPS limits per path, mount or global)

**Edition:** Vault Community Edition (OSS) · **Minimum Vault version:** 1.15+ (rate-limit quotas,
`sys/quotas/config` and `sys/quotas/rate-limit/*` exist since Vault 1.5; `enable_rate_limit_response_headers`
is newer — confirm with `vault read sys/quotas/config` on your version).

`operations/quotas/` shows how to protect a Vault OSS cluster from a runaway client (or a retry
storm) with **rate-limit quotas**: a token-bucket limit on requests per second that applies
globally, per mount, per deeper path or per login role, and returns **HTTP 429 Too Many Requests**
once a client exceeds it. It also covers the quota admin policy, the global quota configuration
(audit logging of rejected requests, response headers, exempt paths) and how to test a quota
safely.

## What it is

A **rate-limit quota** is a named rule stored in Vault at `sys/quotas/rate-limit/<name>`. It says:
"for requests matching this `path` (and optionally this login `role`), allow at most `rate`
requests per `interval` per client; optionally block the client completely for `block_interval`
after it breaches the limit."

Two things it is **not**:

- It is **not** a lease-count quota. Capping the total number of leases in a system or mount is
  an Enterprise-only resource quota; see
  [`../enterprise/namespaces/README.md`](../enterprise/namespaces/README.md) for the
  multi-tenant resource-limits material.
- It is **not** a per-token or per-identity limit in OSS. The request bucket is keyed by
  **client IP address** and enforced **per node** (each node keeps its own counters).

| Field change you want | Quota field | Notes |
|---|---|---|
| "At most N requests per second/minute" | `rate` + `interval` | `rate` is a float: requests allowed per `interval` (default `1` second). `rate=100` = 100 req/s; `rate=1000 interval=60` = 1000 req/min. |
| "Once they hit the limit, lock them out for a while" | `block_interval` | Duration string, e.g. `"30s"`. Until it elapses the client gets 429 for **all** requests, even to paths outside this quota. |
| "Only this mount / path / login role" | `path`, `role` | Blank `path` = global quota. `path` may point at a mount (`secret`), a deeper path (`secret/data/app/config`) or end with `*` (`secret/data/app/*`). `role` applies to auth mounts that have roles. |

**There is no `burst` field.** Some blog posts and older examples show
`vault write sys/quotas/rate-limit/<name> rate=500 burst=1000 path="secret/*"`, but the official
quota documentation and API parameter list define only `rate`, `interval`, `block_interval`,
`path`, `role` (plus Enterprise-only `inheritable`, `group_by`, `secondary_rate`). Do **not** pass
`burst`; it is not a documented parameter. Burst-like behaviour comes from the token-bucket
algorithm itself: a client may use up to the bucket's capacity immediately, then is refilled at
`rate` per `interval`. Choose `rate`/`interval` accordingly (and `block_interval` to add a
penalty). All examples in this folder use only documented fields.

## When to use it / When NOT to use it

**When to use it**

- One workload or tenant is hammering `secret/` or `transit/` and starving everyone else.
- You want to cap login attempts on an auth mount role (e.g. AppRole) or requests to a
  high-cost path (large KV reads, PKI issuance).
- You need a safety net against retry storms after a dependency outage — a global quota with a
  `block_interval` stops a client from making things worse.
- You want rejected requests visible: enable `enable_rate_limit_audit_logging` and alert on
  violations.

**When NOT to use it**

- You want to revoke or shorten the life of a leaked credential — that is lease/token revocation,
  see [`../runbooks/rotate-revoke.md`](../runbooks/rotate-revoke.md) or
  [`../runbooks/README.md`](../runbooks/README.md).
- You want to limit how many leases exist in a mount — Enterprise lease-count quotas, see
  [`../enterprise/namespaces/README.md`](../enterprise/namespaces/README.md).
- You want to monitor traffic levels — see [`../telemetry/README.md`](../telemetry/README.md)
  (`vault.quota.rate_limit.violation` and request latency metrics).
- You need to block a specific abusive token outright — revoke it (see
  [`../../vault-core/rotate-revoke.md`](../../vault-core/rotate-revoke.md)).

## How it works

```
   client (IP 203.0.113.10)                         Vault node A (active)
        │                                                 │
        │  GET /v1/secret/data/app/config                 │
        ├────────────────────────────────────────────────►│  1. pick most specific quota:
        │                                                 │     role > full path > mount > global
        │                                                 │  2. bucket for client IP 203.0.113.10:
        │                                                 │        capacity = rate (per interval)
        │                                                 │        refill   = rate / interval
        │                                                 │  3. token available?
        │                                                 │       yes → serve, decrement bucket
        │◄──────────── 200 OK ────────────────────────────┤       no  → 429 Too Many Requests
        │                                                 │              (+ Retry-After if headers
        │◄──────────── 429 Too Many Requests ─────────────┤               enabled; block client for
        │                                                 │               block_interval if set)
        │                                                 │
        │   Standby nodes enforce their own counters per client IP.
```

Verified behaviours (official quota documentation and validated design):

- **Algorithm:** token bucket. A quota set to `rate=100 interval=1` allows a burst of requests up
  to the bucket size immediately and then refills at 100 requests per second.
- **Scope:** per unique client IP address, per node; the limit is not shared across nodes.
- **Precedence:** the most specific rule wins — a quota for an auth role on a mount beats a quota
  for a full path, which beats a mount quota, which beats the global quota (blank `path`). Only
  one rate-limit rule can exist for a given path.
- **Response:** once the limit is exceeded Vault answers with **HTTP 429 Too Many Requests**.
  With `block_interval` set, the client is blocked from **all** subsequent requests until the
  interval elapses, not just requests to that path.
- **Response headers:** with `enable_rate_limit_response_headers=true`, responses carry
  `X-Ratelimit-Limit`, `X-Ratelimit-Remaining` and `X-Ratelimit-Reset`; blocked requests also
  carry `Retry-After` (seconds until reset) so well-behaved clients can back off.
- **Audit logging:** requests rejected by a rate limit are **not** audit-logged by default. Set
  `enable_rate_limit_audit_logging=true` on `sys/quotas/config` to log them (watch performance if
  rejection volume is high).
- **Exempt paths:** by default these are exempt from rate limiting:
  `sys/generate-recovery-token/attempt`, `sys/generate-recovery-token/update`,
  `sys/generate-root/attempt`, `sys/generate-root/update`, `sys/health`, `sys/seal-status`,
  `sys/unseal`. Operators can override the set with `rate_limit_exempt_paths` (see the
  configuration docs for the matching `absolute_rate_limit_exempt_paths`) on `sys/quotas/config`.

## Prerequisites

- **Edition:** Vault OSS (Community Edition). Rate-limit quotas are available in both
  Community and Enterprise editions; the OSS version keys strictly per client IP.
- **Vault CLI / server 1.15+** (see the version note in the badge above; if you are on 1.5-1.14
  the core quota commands still work, check `enable_rate_limit_response_headers` support with
  `vault read sys/quotas/config`).
- **Dev server is enough** for the walkthrough: all commands run against `vault server -dev`
  (in-memory, local development only).
- **Access:** creating, updating and deleting quotas is a restricted, administrative operation.
  On a real cluster use a token with `quota-admin` (or equivalent) — not root, not an
  application token.
- Tools: `vault`, `curl`, optionally `jq`.

## Step-by-step walkthrough

Full runnable version with expected output: [`examples/basic/README.md`](examples/basic/README.md).
Policies: [`policies/quota-admin.hcl`](policies/quota-admin.hcl) (manage quotas) and
[`policies/quota-reader.hcl`](policies/quota-reader.hcl) (read-only visibility). JSON payload
templates: [`config/quotas-config.json`](config/quotas-config.json),
[`config/global-rate-limit.json`](config/global-rate-limit.json),
[`config/kv-path-rate-limit.json`](config/kv-path-rate-limit.json).

1. **Start a dev server** (in-memory, local development only) and export its address and root
   token:

   ```bash
   export VAULT_ADDR="http://127.0.0.1:8200"
   export VAULT_TOKEN="<ROOT_TOKEN>"
   ```

2. **Write the quota policies** and issue short-lived tokens (explicit TTLs):

   ```bash
   vault policy write quota-admin  ./policies/quota-admin.hcl
   vault policy write quota-reader ./policies/quota-reader.hcl
   vault token create -policy=quota-admin  -ttl=15m -max-ttl=1h -display-name=quota-admin  -field=token > /tmp/quota-admin-token
   vault token create -policy=quota-reader -ttl=10m -max-ttl=1h -display-name=quota-reader -field=token > /tmp/quota-reader-token
   ```

3. **Turn on quota options** with the admin token (audit-log rejections, return rate-limit
   headers):

   ```bash
   QUOTA_ADMIN_TOKEN="$(cat /tmp/quota-admin-token)"
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/config \
     enable_rate_limit_audit_logging=true enable_rate_limit_response_headers=true
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault read sys/quotas/config
   ```

   Expected keys: `enable_rate_limit_audit_logging true`,
   `enable_rate_limit_response_headers true`, `rate_limit_exempt_paths []`,
   `absolute_rate_limit_exempt_paths []`.

4. **Prepare a mount to protect** (explicit TTLs) and one placeholder value:

   ```bash
   vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
     || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
   vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
   vault kv put secret/app/config username="app" password="changeme"
   ```

5. **Create quotas** — one global safety net and one per-path rule:

   ```bash
   # Global quota: blank path = applies to the whole API for each client IP. 200 req/s.
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/rate-limit/global-rate rate=200 interval=1

   # Deeper-path quota: KV v2 app data under secret/data/app/*, 50 req/s, 30s penalty block.
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/rate-limit/kv-app \
     path="secret/data/app/*" rate=50 interval=1 block_interval="30s"

   # A deliberately tight quota used in step 6 to trigger 429 on a local dev server.
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/rate-limit/kv-tight \
     path="secret/data/demo/*" rate=2 interval=1 block_interval="5s"
   ```

6. **Observe the 429** by reading a KV key under the tight quota a few times in a row from the
   same client IP (a dev server has one node and one bucket per client IP):

   ```bash
   vault kv put secret/demo/item value="changeme"
   for i in 1 2 3 4 5 6; do
     curl -s -o /dev/null -D /tmp/quota-headers.txt \
       -w "request $i -> HTTP %{http_code}\n" \
       -H "X-Vault-Token: $VAULT_TOKEN" "$VAULT_ADDR/v1/secret/data/demo/item"
   done
   grep -iE '^(HTTP/|x-ratelimit-|retry-after)' /tmp/quota-headers.txt
   ```

   Expected: two requests succeed (`200`), the rest are rejected (`429`) and the last response
   carries `X-Ratelimit-Limit`, `X-Ratelimit-Remaining`, `X-Ratelimit-Reset` and (because it was
   blocked) `Retry-After`. For the next 5 seconds even unrelated paths from this client IP are
   blocked by this quota's `block_interval`. Wait ~6 seconds and the client is allowed again.

7. **List, read and delete quota rules:**

   ```bash
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault list sys/quotas/rate-limit
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault read sys/quotas/rate-limit/kv-app
   VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault delete sys/quotas/rate-limit/kv-tight
   ```

   `vault read` shows `rate`, `interval`, `block_interval`, `path`, `role` (`n/a` when unset),
   `name` and `type rate-limit`.

## Verification

Read-only checks, safe against any cluster or the dev server:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"   # or https://<VAULT_ADDR>
VAULT_TOKEN="$(cat /tmp/quota-admin-token)" bash ./verify.sh
```

What `verify.sh` prints (`[OK]` / `[FAIL]`, never secret values):

| Check | Expected output |
|---|---|
| Vault status | initialized, unsealed, version |
| Policies | `[OK] policy quota-admin exists`, `[OK] policy quota-reader exists` |
| Quota configuration (`sys/quotas/config`) | `enable_rate_limit_audit_logging`, `enable_rate_limit_response_headers`, exempt path lists |
| Quota rules (`sys/quotas/rate-limit`) | one `[OK]` line per rule found, printing `rate`, `interval`, `block_interval`, `path` |
| Capability probes | `sys/quotas/config` → `[read update]` for quota-admin, `[read]` for quota-reader; `sys/quotas/rate-limit` → `[list]` |
| Current token metadata | `display_name`, `policies`, `ttl`, `renewable` |

Manual one-liners:

```bash
vault read sys/quotas/config
vault list sys/quotas/rate-limit
vault read sys/quotas/rate-limit/global-rate
vault token capabilities sys/quotas/rate-limit/global-rate
```

Expected HTTP shape when a quota rejects a request (with response headers enabled):

```text
HTTP/1.1 429 Too Many Requests
X-Ratelimit-Limit: 2
X-Ratelimit-Remaining: 0
X-Ratelimit-Reset: 1
Retry-After: 5
```

## Rotation and revocation

Summary — full commands in [`rotate-revoke.md`](rotate-revoke.md):

- **Admin and reader tokens:** short-lived by design (admin 15m TTL / 1h cap, reader 10m / 1h).
  Re-issue with `vault token create -policy=quota-admin -ttl=15m -max-ttl=1h ...`, then revoke the
  old token by accessor (`vault token revoke -accessor "<ACCESSOR>"`).
- **Quota rules:** change or delete with `vault write sys/quotas/rate-limit/<name> ...` (update
  in place) or `vault delete sys/quotas/rate-limit/<name>`. To lift a block quickly, delete or
  raise the rule; clients recover on the next bucket refill (or after `block_interval`).
- **Global config:** to stop logging rejections or stop emitting headers, write
  `vault write sys/quotas/config enable_rate_limit_audit_logging=false enable_rate_limit_response_headers=false`
  (a write replaces the fields you send).
- **Policy:** `vault policy write quota-admin ./policies/quota-admin.hcl` updates in place; after
  revoking all bound tokens, `vault policy delete quota-admin`.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| A client suddenly gets `429 Too Many Requests` on everything, including unrelated paths | A quota with `block_interval` was breached; the client IP is blocked for the whole interval | Wait for `block_interval` to elapse, or delete/update the quota. The block applies to all requests from that IP, not just the quota path. |
| Clients see `403`/timeout instead of `429` on a multi-node cluster | Each node enforces its own bucket per client IP; a load balancer spreads requests and per-node thresholds appear higher/slower | Expect per-node limits; size `rate` for per-node traffic. Read `vault read sys/quotas/rate-limit/<name>` on any node (rules are replicated, counters are not). |
| `vault write sys/quotas/rate-limit/x ... burst=1000` has no effect or errors | `burst` is not a Vault quota parameter | Remove `burst`. Use `rate` + `interval` (bucket size and refill) and `block_interval` (penalty). |
| Global quota not limiting as expected | Blank `path` rule is overridden by more specific mount/path/role quotas; exempt paths bypass quotas | Check `vault list sys/quotas/rate-limit` and each rule's `path`/`role`. `sys/health`, `sys/seal-status`, `sys/unseal` etc. are exempt by default. |
| Rejected requests are missing from the audit log | Rate-limit rejections are not audit-logged unless enabled | `vault write sys/quotas/config enable_rate_limit_audit_logging=true` (and make sure at least one audit device is enabled — see [`../audit/README.md`](../audit/README.md)). |
| No `X-Ratelimit-*` or `Retry-After` headers on responses | `enable_rate_limit_response_headers` is false (default) | `vault write sys/quotas/config enable_rate_limit_response_headers=true` and repeat the request. |
| `vault list sys/quotas/rate-limit` returns `permission denied` | Token lacks `list` on `sys/quotas/rate-limit` | Use `quota-admin`/`quota-reader` (or root on a dev server); check `vault token capabilities sys/quotas/rate-limit`. |
| Rule created on a path that does not exist yet never fires | Quotas match requests to that path; no requests, no hits | Create the mount/path first, then the quota — reuse the same `path` value the API uses (e.g. `secret/data/app/*` for KV v2). |

## Security notes

- **Least privilege:** `quota-admin` can only read/update `sys/quotas/config` and
  create/read/update/delete/list `sys/quotas/rate-limit/*`. Per the quota API docs these are
  administrative endpoints but they do **not** require the `sudo` capability, so the policy
  deliberately does not grant it. Neither policy can read secrets, manage tokens or change
  mounts.
- **Short TTLs:** use short-lived tokens (admin 15m, reader 10m, `-max-ttl=1h`) for quota work.
  Do not deploy application tokens with `quota-admin`.
- **Blast radius of a quota:** a global quota or a `block_interval` affects every client behind
  the same IP (NAT/proxy!) on that node. Prefer path- or role-scoped quotas, modest
  `block_interval`s and response headers so clients back off instead of retrying blindly.
- **Rejected requests are invisible by default:** enable
  `enable_rate_limit_audit_logging=true` when you need traceability, and alert on
  `vault.quota.rate_limit.violation` in your monitoring (see [`../telemetry/README.md`](../telemetry/README.md)).
- **Tune before enforcing:** measure normal traffic with telemetry first; a too-tight quota is an
  outage you caused yourself.
- **Enterprise:** identity-based/collective grouping modes, inheritable multi-tenant limits and
  lease-count quotas are Enterprise-only features; OSS keys on client IP per node. Pointer:
  [`../enterprise/namespaces/README.md`](../enterprise/namespaces/README.md).

## Related

- [`examples/basic/README.md`](examples/basic/README.md) — runnable dev-server walkthrough with a 429 demo.
- [`verify.sh`](verify.sh) — read-only verification for this topic.
- [`rotate-revoke.md`](rotate-revoke.md) — token rotation, quota removal and teardown.
- [`policies/quota-admin.hcl`](policies/quota-admin.hcl) and [`policies/quota-reader.hcl`](policies/quota-reader.hcl).
- [`config/quotas-config.json`](config/quotas-config.json), [`config/global-rate-limit.json`](config/global-rate-limit.json),
  [`config/kv-path-rate-limit.json`](config/kv-path-rate-limit.json) — API payload templates.
- [`../telemetry/README.md`](../telemetry/README.md) — metrics and alerting (including violation metrics).
- [`../hardening/README.md`](../hardening/README.md) — listener, audit devices, least privilege.
- [`../runbooks/README.md`](../runbooks/README.md) — incident handling when a client misbehaves.
- [`../../use-cases/mid/M1.16-quotas-rate-limits-per-path.md`](../../use-cases/mid/M1.16-quotas-rate-limits-per-path.md) — use case: rate-limit quotas per path.
- [`../../vault-core/README.md`](../../vault-core/README.md) — core concepts and policy language.
