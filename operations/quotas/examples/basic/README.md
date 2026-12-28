# quotas — basic walkthrough (dev server, quota admin policy, global and per-path limits, 429)

This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.
Nothing here touches a real cluster, real clients or production traffic.

You will write the `quota-admin` and `quota-reader` policies, issue short-lived tokens, enable
quota options, create a global quota plus a per-path quota, and deliberately trigger
**HTTP 429 Too Many Requests** with a tight quota on a scratch path.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`); `curl`; optionally `jq`.
- A free local port `8200`. Start from a clean shell:
  ```bash
  unset VAULT_ADDR VAULT_TOKEN QUOTA_ADMIN_TOKEN QUOTA_READER_TOKEN
  ```

## Step 1 — start the in-memory dev server

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Copy the `Root Token:` value printed by the server and export it in a second terminal:

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"      # the dev root token printed by the server
vault status                           # Sealed: false, Storage: inmem
```

## Step 2 — write the quota policies and issue short-lived tokens

```bash
vault policy write quota-admin  ../../policies/quota-admin.hcl
vault policy write quota-reader ../../policies/quota-reader.hcl
vault policy list

# Explicit TTLs: admin 15 minutes (cap 1h), reader 10 minutes (cap 1h). Values are written to
# files, never printed.
vault token create -policy=quota-admin  -ttl=15m -max-ttl=1h -display-name=quota-admin  -field=token > /tmp/quota-admin-token
vault token create -policy=quota-reader -ttl=10m -max-ttl=1h -display-name=quota-reader -field=token > /tmp/quota-reader-token
QUOTA_ADMIN_TOKEN="$(cat /tmp/quota-admin-token)"
QUOTA_READER_TOKEN="$(cat /tmp/quota-reader-token)"
```

## Step 3 — enable quota options (as quota-admin)

```bash
# Audit-log rejected requests and return X-Ratelimit-* / Retry-After headers.
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/config \
  enable_rate_limit_audit_logging=true enable_rate_limit_response_headers=true

VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault read sys/quotas/config
```

Expected keys: `enable_rate_limit_audit_logging true`,
`enable_rate_limit_response_headers true`, `rate_limit_exempt_paths []`,
`absolute_rate_limit_exempt_paths []`.

The same write can be sent as JSON (payload templates live in `config/`):

```bash
# config/quotas-config.json -> { "enable_rate_limit_audit_logging": true, "enable_rate_limit_response_headers": true }
curl -sS -H "X-Vault-Token: $QUOTA_ADMIN_TOKEN" -H "Content-Type: application/json" \
  --request POST --data @../../config/quotas-config.json "$VAULT_ADDR/v1/sys/quotas/config"
```

## Step 4 — enable a KV mount to protect and write one placeholder value

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/app/config username="app" password="changeme"
vault kv put secret/demo/item value="changeme"
```

## Step 5 — create a global quota and a per-path quota

```bash
# Global quota: blank path = one rate limiter for the whole API, per client IP. 200 requests/s.
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/rate-limit/global-rate rate=200 interval=1

# Per-path quota: KV v2 app data under secret/data/app/*, 50 requests/s, and a client that
# breaches it is blocked from ALL requests for 30 seconds.
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/rate-limit/kv-app \
  path="secret/data/app/*" rate=50 interval=1 block_interval="30s"

VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault list sys/quotas/rate-limit
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault read sys/quotas/rate-limit/kv-app
```

Expected read output for `kv-app`: `path secret/data/app/`, `rate 50`, `interval 1`,
`block_interval 30`, `role n/a`, `type rate-limit`. There is no `burst` field — `rate` and
`interval` define the token bucket, `block_interval` defines the penalty.

The JSON equivalents are in `config/`:

```bash
# config/global-rate-limit.json -> { "rate": 200, "interval": 1 }   (no path = global)
curl -sS -H "X-Vault-Token: $QUOTA_ADMIN_TOKEN" -H "Content-Type: application/json" \
  --request POST --data @../../config/global-rate-limit.json "$VAULT_ADDR/v1/sys/quotas/rate-limit/global-rate"

# config/kv-path-rate-limit.json -> { "path": "secret/data/app/*", "rate": 50, "interval": 1, "block_interval": "30s" }
curl -sS -H "X-Vault-Token: $QUOTA_ADMIN_TOKEN" -H "Content-Type: application/json" \
  --request POST --data @../../config/kv-path-rate-limit.json "$VAULT_ADDR/v1/sys/quotas/rate-limit/kv-app"
```

(Re-writing the same name replaces the rule with the same values — safe to repeat.)

## Step 6 — trigger 429 with a deliberately tight quota

```bash
# Scratch quota for the demo prefix only: 2 requests/s, 5 second block after a breach.
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/rate-limit/kv-tight \
  path="secret/data/demo/*" rate=2 interval=1 block_interval="5s"

# Six quick reads from the same client IP (one dev node = one bucket per client IP).
for i in 1 2 3 4 5 6; do
  curl -s -o /dev/null -D /tmp/quota-headers.txt \
    -w "request $i -> HTTP %{http_code}\n" \
    -H "X-Vault-Token: $VAULT_TOKEN" "$VAULT_ADDR/v1/secret/data/demo/item"
done
grep -iE '^(HTTP/|x-ratelimit-|retry-after)' /tmp/quota-headers.txt
```

Expected shape: the first requests return `200`, later ones return `429 Too Many Requests`. The
exact split depends on timing — the bucket refills at 2 requests per second. Once rejected, the
`block_interval` keeps this client IP blocked for 5 seconds **for every path**, and the final
response shows headers like:

```text
HTTP/1.1 429 Too Many Requests
X-Ratelimit-Limit: 2
X-Ratelimit-Remaining: 0
X-Ratelimit-Reset: 1
Retry-After: 5
```

Wait about 6 seconds, then confirm the client recovers:

```bash
vault kv get -field=value secret/demo/item      # prints: changeme
```

## Step 7 — prove read-only visibility for the reader token

```bash
VAULT_TOKEN="$QUOTA_READER_TOKEN" vault read sys/quotas/config
VAULT_TOKEN="$QUOTA_READER_TOKEN" vault list sys/quotas/rate-limit
VAULT_TOKEN="$QUOTA_READER_TOKEN" vault read sys/quotas/rate-limit/global-rate

# ...but the reader token cannot change or delete anything:
VAULT_TOKEN="$QUOTA_READER_TOKEN" vault write sys/quotas/rate-limit/global-rate rate=1000    # permission denied (expected)
VAULT_TOKEN="$QUOTA_READER_TOKEN" vault delete sys/quotas/rate-limit/kv-tight              # permission denied (expected)
VAULT_TOKEN="$QUOTA_READER_TOKEN" vault token capabilities sys/quotas/rate-limit/global-rate   # [read]
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault token capabilities sys/quotas/rate-limit/global-rate    # [create delete read update]
```

## Step 8 — delete the tight demo quota

```bash
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault delete sys/quotas/rate-limit/kv-tight
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault list sys/quotas/rate-limit     # kv-app, global-rate remain
```

## Step 9 — verify

Run the read-only checks and compare with the expected `[OK]` lines:
[`../../verify.sh`](../../verify.sh).

```bash
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" bash ../../verify.sh
```

`verify.sh` prints `[OK]`/`[FAIL]` per check: initialized + unsealed, both policies present,
`sys/quotas/config` readable with its flags printed, every quota rule listed and read back
(`rate`, `interval`, `block_interval`, `path`, `role`, `type`), capability probes and token
metadata. It never prints secret values.

## Step 10 — rotate / revoke / tear down

Token rotation by accessor, deleting quotas, resetting `sys/quotas/config`, deleting policies,
disabling the mount and stopping the dev server are all in
[`../../rotate-revoke.md`](../../rotate-revoke.md).

```bash
# Quick version with the root token still in VAULT_TOKEN:
vault delete sys/quotas/rate-limit/kv-app
vault delete sys/quotas/rate-limit/global-rate
vault write sys/quotas/config enable_rate_limit_audit_logging=false enable_rate_limit_response_headers=false
vault token revoke "$QUOTA_ADMIN_TOKEN"
vault token revoke "$QUOTA_READER_TOKEN"
vault policy delete quota-admin
vault policy delete quota-reader
vault secrets disable secret/
rm -f /tmp/quota-admin-token /tmp/quota-reader-token /tmp/quota-headers.txt
unset QUOTA_ADMIN_TOKEN QUOTA_READER_TOKEN
# Then press Ctrl+C in Terminal 1 to discard the in-memory dev server.
```

## What just happened

- **Rate + interval + block_interval, no burst:** `rate=2 interval=1` gives a token bucket that
  holds 2 requests and refills 2 per second; `block_interval="5s"` adds a hard penalty for the
  whole client IP after the first rejection. The official parameter list has no `burst` field.
- **Per client IP, per node:** on a dev server everything comes from `127.0.0.1` on one node, so
  the loop trips the quota quickly. On a cluster each node keeps its own bucket per client IP
  and the most specific rule wins (role > full path > mount > global).
- **429 is the contract:** rejected requests get `429 Too Many Requests`; with
  `enable_rate_limit_response_headers=true` every response also carries `X-Ratelimit-Limit`,
  `X-Ratelimit-Remaining`, `X-Ratelimit-Reset` and blocked ones carry `Retry-After`, so clients
  can back off instead of retrying in a tight loop.
- **Audit trail:** turned on `enable_rate_limit_audit_logging=true` so rejections appear in the
  audit log (off by default). On a real server pair this with an audit device (see
  [`../audit/README.md`](../../../audit/README.md)).
- **Least privilege:** the admin token (15m TTL) can only touch `sys/quotas/config` and
  `sys/quotas/rate-limit/*`; the reader token (10m TTL) can only read them. Neither has `sudo`,
  because the quota endpoints do not require it, and neither can read a single secret.
- **Blast radius of a global quota or a block:** they apply to every client sharing that IP on
  that node. Prefer path-scoped quotas, short `block_interval`s, and response headers so well
  behaved clients back off.
