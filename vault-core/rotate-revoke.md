# vault-core — rotate, revoke and tear down

Every command below is destructive by design. Run them deliberately, with the right token
(an operator token that holds `lease-admin` or root for a throwaway dev server).

## 1. Revoke tokens created by the walkthrough

```bash
# List token accessors (requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke by accessor — no need to know the token value.
vault token revoke -accessor "<ACCESSOR>"

# Or revoke the token value directly.
vault token revoke "$APP_TOKEN"

# Revoke every token under a role prefix (e.g. all tokens created by an AppRole).
vault token revoke -prefix "auth/approle/login/"
```

## 2. Revoke leases

```bash
# Revoke a single lease (dynamic secrets and tokens are leases).
vault lease revoke "<LEASE_ID>"

# Revoke every lease under a prefix, e.g. all credentials issued by one database role.
vault lease revoke -prefix database/creds/app-readonly

# Renew instead of revoke if the credential is still needed.
vault lease renew -increment=30m "<LEASE_ID>"
```

## 3. Rotate the root token (dev walkthrough)

The dev root token is in memory only. On a real cluster follow
[`operations/rekey/rotate-revoke.md`](../operations/rekey/rotate-revoke.md) — rotate the root
token by generating a new one with `vault operator generate-root`, then revoke the old one:

```bash
vault token revoke "<OLD_ROOT_TOKEN>"
```

## 4. Remove the example artefacts

```bash
# Remove the reference policies.
vault policy delete app-read-config
vault policy delete lease-admin

# Remove the KV data (metadata and all versions) and disable the mount.
vault kv metadata delete secret/app/config
vault secrets disable secret/

# Confirm.
vault policy list
vault secrets list
```

## 5. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because storage is in memory,
all policies, mounts, secrets, unseal keys and tokens are discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR
rm -f /tmp/app-token
```
