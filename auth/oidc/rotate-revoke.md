# oidc — rotate, revoke and tear down

Every command below is destructive or security-relevant by design. Run Vault commands with an
operator token (root on a throwaway dev server, or a policy granting OIDC auth management paths).
Nothing here prints the client secret, ID tokens, Vault tokens or secret values.

## 1. Rotate the OIDC client secret

Rotate at the provider first (create a new secret for the same client so old and new overlap),
then re-write the mount config, then retire the old secret at the provider.

```bash
# 1. Write the config again with the NEW client secret. Every other field stays the same.
#    The client secret is read from your secrets manager via an environment variable and is
#    passed on stdin JSON, so it does not appear in process arguments.
export OIDC_CLIENT_SECRET="<CLIENT_SECRET>"
vault write auth/oidc/config - <<EOF
{
  "oidc_discovery_url": "<OIDC_DISCOVERY_URL>",
  "oidc_client_id": "<CLIENT_ID>",
  "oidc_client_secret": "$OIDC_CLIENT_SECRET",
  "bound_issuer": "<OIDC_DISCOVERY_URL>",
  "default_role": "human-readonly"
}
EOF
unset OIDC_CLIENT_SECRET

# 2. Read back only non-sensitive fields (never print the whole config response).
vault read -format=json auth/oidc/config \
  | grep -E '"(oidc_discovery_url|oidc_client_id|bound_issuer|default_role)"'

# 3. Verify with a real browser login (needs the provider), then delete the old secret at the IdP.
```

The config write is validated by a **live fetch** of the discovery URL, so run it where Vault can
reach the provider. If a rotation window overlaps, the newest secret must be the one in Vault
before the provider invalidates the old one.

## 2. Rotate the role (redirect URIs, scopes, policies, TTLs)

```bash
# Edit config/oidc-role-human-readonly.json (policies, TTLs, redirect URIs, groups_claim), then:
vault write auth/oidc/role/human-readonly - < config/oidc-role-human-readonly.json
vault read -format=json auth/oidc/role/human-readonly \
  | grep -E '"(role_type|user_claim|groups_claim|oidc_scopes|allowed_redirect_uris|token_policies|token_ttl|token_max_ttl|token_type)"'

# Rotate by name instead: create human-readonly-v2 with the same or tighter payload,
# switch users to role=human-readonly-v2, then delete the old role.
vault write auth/oidc/role/human-readonly-v2 - < config/oidc-role-human-readonly.json
vault delete auth/oidc/role/human-readonly
```

Role changes apply to the next login; already-issued tokens keep their TTL until expiry.

## 3. Rotate or remove the group-to-policy mapping

```bash
# Point the external identity group at a different policy set.
vault write identity/group name="vault-readonly" type="external" policies="oidc-readonly-app"

# Remove the mapping entirely: members of the IdP group lose the policy at their next login.
vault delete identity/group/name/vault-readonly
```

## 4. Revoke tokens and leases

```bash
# Check which login path minted an OIDC token: `vault token lookup` shows `path`, normally
# auth/oidc/oidc/callback for the browser flow. Revoke every token issued through that path
# (root / sudo on the path). -mode=path replaces the old -prefix flag on Vault 1.15+.
vault token revoke -mode=path "auth/oidc/oidc/callback"
# Older CLIs: vault token revoke -prefix "auth/oidc/oidc/callback/"

# Or revoke individual tokens by accessor (listing accessors requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | grep -o '"[^"]*"' | tr -d '"'
vault token revoke -accessor "<ACCESSOR>"

# Revoke a known token value directly (also revokes child tokens and their leases).
vault token revoke "$TOKEN"

# Revoke leases created by those tokens (dynamic secrets, certificates, ...).
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"
```

## 5. Remove roles, mappings, policies and the mount

There is no documented delete call for `auth/oidc/config`; the config is removed with the mount.

```bash
# Delete the role, the external group mapping, the policies and the KV data, then disable
# the auth method (disabling revokes every token it issued and removes its config and roles).
vault delete auth/oidc/role/human-readonly
vault delete identity/group/name/vault-readonly
vault policy delete oidc-readonly-app
vault policy delete oidc-login-helper
vault kv metadata delete secret/app/config
vault secrets disable secret/
vault auth disable oidc/
```

## 6. Verify removal

```bash
vault auth list
vault policy list
vault secrets list
vault list identity/group/name
```

Expected: `oidc/` is gone from `vault auth list`; the two policies are gone; `secret/` is gone;
`vault-readonly` is gone from the identity group names. Then:

```bash
bash verify.sh || true   # reports the missing mount as [FAIL]; expected after teardown
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`; all state is discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR OIDC_CLIENT_SECRET
```

Rotate the client secret at the provider as well after any suspected exposure, and remember that
tokens already issued stay valid until their TTL unless revoked or the mount is disabled.
