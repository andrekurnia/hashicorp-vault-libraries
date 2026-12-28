# Token auth method — basic walkthrough

Ordered, copy-paste walkthrough for the `auth/token/` folder. Run every block from the
`auth/token/` folder of this repository (`cd auth/token`) on a machine with the `vault` CLI
installed. Everything runs against a **throwaway in-memory dev server** — never do this against a
production cluster.

Outputs shown are trimmed for brevity. Real tokens are written to `/tmp` with `chmod 600` and are
never echoed to the terminal or pasted into documentation.

## 1. Start a dev server and point the CLI at it

```bash
# Terminal 1: in-memory dev server on http://127.0.0.1:8200 with a known root token.
# DEV MODE ONLY: unsealed, in-memory storage, root token is whatever you pass here.
vault server -dev -dev-root-token-id="<ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

```bash
# Terminal 2: export the address and the dev root token for the operator commands below.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status
```

Expected: `Sealed false`, `Storage type inmem`.

## 2. Enable KV v2 and store one non-sensitive placeholder

```bash
# KV v2 with explicit lease TTLs. `default` is attached to every token automatically.
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/

# One placeholder secret the minted tokens will be allowed to read.
vault kv put secret/app/config endpoint="https://<APP_ENDPOINT>" timeout="30s"
```

## 3. Write the reference policies

```bash
# Read-only consumer policy: the only policy tokens minted against `deployer` may receive.
vault policy write app-read-config policies/app-read-config.hcl

# Delegated minting: allows a non-root caller to create tokens against the `deployer` role.
vault policy write token-role-deployer policies/token-role-deployer.hcl

# Operator policy: list accessors (sudo) and revoke tokens by accessor or value.
vault policy write token-ops-auditor policies/token-ops-auditor.hcl

vault policy list
```

Expected: `app-read-config`, `token-ops-auditor`, `token-role-deployer` appear in the list.

## 4. Create the `deployer` token role

The role pre-approves what a caller may mint: only `app-read-config`, service tokens only, no
orphans, hard cap of `4h`, unlimited uses (the caller chooses a tighter `-use-limit` if needed).

```bash
# Same payload as config/token-role-deployer.json, sent as JSON on stdin.
vault write auth/token/roles/deployer - < config/token-role-deployer.json

# Inspect the stored role.
vault read auth/token/roles/deployer
```

Equivalent with CLI flags (use one or the other, not both):

```bash
vault write auth/token/roles/deployer \
  allowed_policies="app-read-config" \
  disallowed_policies="root,token-role-deployer,token-ops-auditor" \
  orphan=false renewable=true token_type=service \
  token_explicit_max_ttl=4h token_num_uses=0 token_no_default_policy=false
```

Expected role fields: `allowed_policies [app-read-config]`, `token_type service`,
`token_explicit_max_ttl 4h`, `orphan false`, `renewable true`.

## 5. Mint a service token against the role (operator)

```bash
umask 077
vault token create -role=deployer -ttl=15m -explicit-max-ttl=1h -display-name=demo-deployer \
  -field=token > /tmp/deployer-token
chmod 600 /tmp/deployer-token
export DEPLOYER_TOKEN="$(cat /tmp/deployer-token)"

# Metadata only: TTL, policies, type. (The accessor is captured in step 8.)
vault token lookup -format=json "$DEPLOYER_TOKEN" \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|orphan|path)"'
```

Expected: `"display_name": "demo-deployer.service"` (a role-minted token carries the role name
suffix), `policies` contains `app-read-config` and `default`, `type` is `service`,
`explicit_max_ttl` is `3600`, `ttl` is less than or equal to `900`.

The same request as JSON (equivalent of `config/token-create-request.json`):

```bash
vault write auth/token/create - < config/token-create-request.json
```

Ask what the token may do **before** using it, then use it:

```bash
vault token capabilities "$DEPLOYER_TOKEN" secret/data/app/config
# -> ["read"]

vault token capabilities "$DEPLOYER_TOKEN" secret/data/app/config-write
# -> ["deny"] (no policy block matches)

# Read the secret as the minted token (not as root).
VAULT_TOKEN="$DEPLOYER_TOKEN" vault kv get secret/app/config
```

## 6. Delegate minting to a non-root caller

Prove the token role is the boundary: a token holding **only** `token-role-deployer` can mint
`app-read-config` tokens (allowed by the role) but cannot grant itself anything else.

```bash
umask 077
vault token create -policy=token-role-deployer -ttl=1h -display-name=deployer-caller \
  -field=token > /tmp/deployer-caller-token
chmod 600 /tmp/deployer-caller-token
export CALLER_TOKEN="$(cat /tmp/deployer-caller-token)"

# Allowed: role pre-approves app-read-config, so the subset rule is bypassed.
VAULT_TOKEN="$CALLER_TOKEN" vault token create -role=deployer -ttl=10m -explicit-max-ttl=30m \
  -display-name=delegated -field=token > /tmp/delegated-token
chmod 600 /tmp/delegated-token

# Denied: the caller does not hold policy `token-ops-auditor`, and the role does not allow it.
VAULT_TOKEN="$CALLER_TOKEN" vault token create -policy=token-ops-auditor -ttl=5m || echo "denied as expected"
```

Expected: the first create succeeds; the second prints `permission denied` and the `denied as
expected` fallback.

## 7. Compare a batch token and a one-shot token

```bash
# Batch token: no accessor, not renewable, cannot be revoked early. Short TTL only.
vault token create -type=batch -policy=app-read-config -ttl=5m -display-name=demo-batch -field=token \
  > /tmp/batch-token
chmod 600 /tmp/batch-token
export BATCH_TOKEN="$(cat /tmp/batch-token)"

vault token lookup -format=json "$BATCH_TOKEN" \
  | grep -E '"(display_name|policies|ttl|renewable|type|accessor)"'
# -> "type": "batch", "renewable": false, "accessor": ""

# Renewal of a batch token is refused:
vault token renew "$BATCH_TOKEN" || echo "batch tokens are not renewable"

# One-shot token: at most two requests in total (lookup-self and renew count too).
vault token create -policy=app-read-config -ttl=10m -use-limit=2 -display-name=demo-oneshot \
  -field=token > /tmp/oneshot-token
chmod 600 /tmp/oneshot-token
export ONESHOT_TOKEN="$(cat /tmp/oneshot-token)"

vault token capabilities "$ONESHOT_TOKEN" secret/data/app/config   # request 1: succeeds
vault token capabilities "$ONESHOT_TOKEN" secret/data/app/config   # request 2: succeeds
vault token capabilities "$ONESHOT_TOKEN" secret/data/app/config || echo "use limit exhausted"
```

Expected: `batch tokens are not renewable` after the refused renew, and `use limit exhausted` on
the third call with the one-shot token.

Note: `-type=batch` and `-orphan` are requested directly here because the operator is root. A
role with `token_type=service` forces service tokens, which is why the batch token is created
outside the role.

## 8. Look up, renew and revoke by accessor

The accessor is a non-secret handle: an operator with `token-ops-auditor` can revoke a token
without ever seeing its value. Here root performs the same steps.

```bash
# Find the accessor of the minted service token (metadata only).
export DEPLOYER_ACCESSOR="$(vault token lookup -field=accessor "$DEPLOYER_TOKEN")"
vault token lookup -accessor "$DEPLOYER_ACCESSOR" \
  | grep -E '^(accessor|display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses)\b'

# Renew within the explicit max TTL cap (fails once the cap is reached).
vault token renew -format=json "$DEPLOYER_TOKEN" | grep -E '"(ttl|renewable)"'

# Revoke by accessor: the token and its children die immediately.
vault token revoke -accessor "$DEPLOYER_ACCESSOR"

# Confirm the handle is gone.
vault token lookup -accessor "$DEPLOYER_ACCESSOR" || echo "accessor revoked"

# The revoked token can no longer read anything.
VAULT_TOKEN="$DEPLOYER_TOKEN" vault kv get secret/app/config || echo "token revoked"
```

Expected: renew shows a larger `ttl`, revoke prints `Success! Revoked token (if it existed)`, the
lookup fails, and the KV read is denied.

Finally revoke the delegated caller token and the remaining throwaway tokens, then confirm the
result with the read-only script:

```bash
vault token revoke "$CALLER_TOKEN"
rm -f /tmp/deployer-token /tmp/deployer-caller-token /tmp/delegated-token /tmp/batch-token /tmp/oneshot-token

bash verify.sh
```

## What next

- Verification and expected output: [`../../verify.sh`](../../verify.sh)
- Rotation, revocation and full teardown: [`../../rotate-revoke.md`](../../rotate-revoke.md)
- Folder overview: [`../../README.md`](../../README.md)
