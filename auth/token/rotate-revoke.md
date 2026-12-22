# token — rotate, revoke and tear down

Every command below is destructive by design. Run them deliberately with an operator token that
holds `token-ops-auditor` (or root on a throwaway dev server). Nothing here prints a token value
except where a command explicitly operates on one from an already-exported shell variable.

## 1. Revoke tokens

```bash
# List token accessors (sudo on auth/token/accessors is required; handles, not token IDs).
vault list -format=json auth/token/accessors | grep -o '"[^"]*"' | tr -d '"'

# Revoke by accessor — no need to know or print the token value.
vault token revoke -accessor "<ACCESSOR>"

# Revoke a token value directly (also revokes its child tokens and their leases).
vault token revoke "$DEPLOYER_TOKEN"

# Revoke a token and its children while keeping the children as orphans (root / sudo only).
# Prefer plain revoke; use this only when a child must outlive its parent.
vault token revoke -mode=orphan "$CALLER_TOKEN"

# Revoke every token minted against the `deployer` token role.
# Token paths carry the role name, so path-mode prefix revocation targets them.
# Maps to sys/leases/revoke-prefix/auth/token/create/deployer (root / sudo on that path).
vault token revoke -mode=path "auth/token/create/deployer"

# Revoke the current token (self-service, granted by the default policy).
vault token revoke -self
```

Notes:

- `-mode=path` replaces the old `-prefix` flag on Vault 1.15+. On older CLIs use
  `vault lease revoke -prefix "auth/token/create/deployer"`.
- Batch tokens are not persisted and **cannot be revoked early**; they simply expire. Keep batch
  TTLs short so revocation is never needed.
- Revoking a token revokes leases it created (dynamic secrets included) through its parent chain.
  Orphan tokens escape that chain — revoke them explicitly by accessor.

## 2. Rotate the token role

Changing the role does not touch tokens that already exist; it only bounds future minting.

```bash
# Tighten the role: shorter hard cap and a per-token use limit.
vault write auth/token/roles/deployer - < config/token-role-deployer.json   # edit the JSON first
vault read auth/token/roles/deployer | grep -E 'token_explicit_max_ttl|token_num_uses'

# Rotate every token minted under the old role settings: mint replacements, switch consumers,
# then revoke the old ones by accessor or by role path.
vault token revoke -mode=path "auth/token/create/deployer"
```

Rotate a long-lived token by replacement: create the new token (`vault token create -role=deployer
-ttl=15m -explicit-max-ttl=1h`), deploy it to the consumer, confirm the new token works
(`vault token capabilities "$NEW_TOKEN" secret/data/app/config`), then
`vault token revoke -accessor "<OLD_ACCESSOR>"`.

## 3. Rotate a caller that holds `token-role-deployer`

```bash
# Mint a replacement caller token, switch the caller, revoke the old one by accessor.
vault token create -policy=token-role-deployer -ttl=1h -display-name=deployer-caller -field=token > /tmp/new-caller-token
chmod 600 /tmp/new-caller-token
vault token revoke -accessor "<OLD_CALLER_ACCESSOR>"

# Revoking the caller also revokes the child tokens it minted (non-orphan role).
```

## 4. Remove the example artefacts

```bash
# Delete the token role.
vault delete auth/token/roles/deployer
vault read auth/token/roles/deployer || echo "role deleted"

# Delete the policies (order does not matter; tokens keep their attached policy names until revoked).
vault policy delete app-read-config
vault policy delete token-role-deployer
vault policy delete token-ops-auditor

# Remove the KV data (metadata and all versions) and disable the mount.
vault kv metadata delete secret/app/config
vault secrets disable secret/

# Confirm.
vault policy list
vault secrets list
```

The built-in `token` auth method itself is always mounted and cannot be disabled.

## 5. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because storage is in memory, all
policies, roles and tokens are discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR DEPLOYER_TOKEN CALLER_TOKEN BATCH_TOKEN ONESHOT_TOKEN DEPLOYER_ACCESSOR
rm -f /tmp/deployer-token /tmp/deployer-caller-token /tmp/delegated-token /tmp/batch-token /tmp/oneshot-token /tmp/new-caller-token
```

## 6. Verify the cleanup

```bash
bash verify.sh   # policies and role now report missing; that is expected after teardown
```
