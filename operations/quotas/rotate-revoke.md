# quotas — rotate, revoke and tear down

Every command below is destructive by design. Run them deliberately with an operator token (or
the dev-server root token) from a shell where `VAULT_ADDR` points at the right cluster.

## 1. Rotate the quota admin and reader tokens

Quota tokens are short-lived by design (admin 15m TTL, reader 10m TTL, both capped at 1h).
Rotate them by issuing new ones and revoking the old ones **by accessor** (the accessor can be
read without exposing the token value).

```bash
# Record the old accessors first.
vault token lookup -format=json "$(cat /tmp/quota-admin-token)"  | grep -E '"accessor"'
vault token lookup -format=json "$(cat /tmp/quota-reader-token)" | grep -E '"accessor"'

# Issue replacements with fresh explicit TTLs.
vault token create -policy=quota-admin  -ttl=15m -max-ttl=1h -display-name=quota-admin  -field=token > /tmp/quota-admin-token.new
vault token create -policy=quota-reader -ttl=10m -max-ttl=1h -display-name=quota-reader -field=token > /tmp/quota-reader-token.new

# Revoke the previous tokens by accessor, then swap the files in.
vault token revoke -accessor "<OLD_ADMIN_ACCESSOR>"
vault token revoke -accessor "<OLD_READER_ACCESSOR>"
mv /tmp/quota-admin-token.new  /tmp/quota-admin-token
mv /tmp/quota-reader-token.new /tmp/quota-reader-token
```

Rotate immediately if a quota token was pasted into a ticket, chat or CI log. The admin token can
raise/remove limits; the reader token only discloses limits and exempt paths.

## 2. Revoke leases

Quotas themselves are configuration, not leases. If a token or dynamic credential was issued
during the quota work and is no longer needed, revoke its leases explicitly:

```bash
# Revoke a single lease (tokens and dynamic secrets are leases).
vault lease revoke "<LEASE_ID>"

# Revoke every lease under a prefix, e.g. all credentials from one database role.
vault lease revoke -prefix database/creds/<ROLE_NAME>
```

## 3. Revoke tokens

```bash
# List token accessors (requires sudo on auth/token/accessors; the dev root token has it).
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke by accessor — no need to know the token value.
vault token revoke -accessor "<ACCESSOR>"

# Or revoke by token value while you still hold it.
vault token revoke "$(cat /tmp/quota-admin-token)"
vault token revoke "$(cat /tmp/quota-reader-token)"
```

## 4. Remove the quotas and reset the global configuration

```bash
QUOTA_ADMIN_TOKEN="$(cat /tmp/quota-admin-token)"     # or use a root/operator token

# Delete every example quota rule by name.
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault list sys/quotas/rate-limit
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault delete sys/quotas/rate-limit/kv-tight
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault delete sys/quotas/rate-limit/kv-app
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault delete sys/quotas/rate-limit/global-rate

# Switch off the options enabled during the walkthrough. A write replaces the fields sent, so
# send both flags explicitly; exempt-path lists keep their current (empty) values.
VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault write sys/quotas/config \
  enable_rate_limit_audit_logging=false enable_rate_limit_response_headers=false

VAULT_TOKEN="$QUOTA_ADMIN_TOKEN" vault read sys/quotas/config
```

If you added custom entries to `rate_limit_exempt_paths` or `absolute_rate_limit_exempt_paths`,
restore the previous lists in the same `vault write sys/quotas/config ...` call.

## 5. Delete policies and disable the example mount

```bash
vault policy delete quota-admin
vault policy delete quota-reader

# KV mount created in the walkthrough (explicit TTLs were set with vault secrets tune).
vault secrets disable secret/
```

## 6. Verify the removal

```bash
vault policy list                                  # quota-admin and quota-reader gone
vault list sys/quotas/rate-limit                   # "No value found" / empty once rules are deleted
vault read sys/quotas/config                       # both flags false, exempt path lists as expected
vault secrets list                                 # secret/ no longer mounted
vault token lookup "<OLD_ADMIN_TOKEN>"             # Code: 403, permission denied (expected)
bash ./verify.sh                                   # policy checks now report [FAIL]; no rules listed
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Storage is in memory, so quotas,
policies, mounts and tokens are discarded with the process.

```bash
unset VAULT_TOKEN QUOTA_ADMIN_TOKEN VAULT_ADDR
rm -f /tmp/quota-admin-token /tmp/quota-admin-token.new /tmp/quota-reader-token /tmp/quota-reader-token.new /tmp/quota-headers.txt
```
