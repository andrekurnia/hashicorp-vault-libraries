# jwt — rotate, revoke and tear down

Every command below is destructive or security-relevant by design. Run Vault commands with an
operator token (root on a throwaway dev server, or a policy granting the JWT auth management
paths). Nothing here prints private keys, JWTs, tokens or secret values.

## 1. Rotate the JWT signing keys

**Static keys (`jwt_validation_pubkeys`):** overlap old and new keys so tokens minted during the
switch still validate. `@file` reads only one file per value, so pass both PEMs in one argument.

```bash
# 1. CI platform starts signing with the NEW key; add the new public key next to the old one.
vault write auth/jwt/config \
  jwt_validation_pubkeys="$(cat /path/to/old.pem),$(cat /path/to/new.pem)" \
  bound_issuer="https://ci.example.internal" \
  jwt_supported_algs="RS256" \
  default_role="ci-deploy"

# 2. Wait for the longest JWT lifetime issued by the old key to pass (minutes), then drop the old key.
vault write auth/jwt/config \
  jwt_validation_pubkeys=@/path/to/new.pem \
  bound_issuer="https://ci.example.internal" \
  jwt_supported_algs="RS256" \
  default_role="ci-deploy"
```

**JWKS or OIDC discovery:** rotate at the issuer (publish the new key in the JWKS alongside the old
one, switch signing, then retire the old key). Vault refreshes the key set from `jwks_url` /
`oidc_discovery_url`; no Vault config change is needed. To switch from static keys to JWKS:

```bash
vault write auth/jwt/config - < config/jwt-auth-config.json   # jwks_url + bound_issuer (needs network)
```

Note: `jwks_url` / `oidc_discovery_url` config writes are validated by a **live fetch** from Vault,
so run this where Vault can reach the issuer.

## 2. Rotate the role (audience, bound claims, TTLs)

```bash
# Edit config/jwt-role-ci-deploy.json (new audience, repository, ref, or tighter TTLs), then:
vault write auth/jwt/role/ci-deploy - < config/jwt-role-ci-deploy.json
vault read auth/jwt/role/ci-deploy | grep -E 'role_type|user_claim|bound_|claim_mappings|token_'

# Rotate to a new role name: create role ci-deploy-v2 with the same or updated payload,
# switch CI to log in with role=ci-deploy-v2, then delete the old role.
vault write auth/jwt/role/ci-deploy-v2 - < config/jwt-role-ci-deploy.json
vault delete auth/jwt/role/ci-deploy
```

Role changes apply to the next login; already-issued tokens keep their TTL until expiry.

## 3. Revoke tokens and leases

```bash
# Revoke every token issued through this mount's login path (root / sudo on the path).
# -mode=path replaces the old -prefix flag on Vault 1.15+.
vault token revoke -mode=path "auth/jwt/login"
# Older CLIs: vault token revoke -prefix "auth/jwt/login/"

# Or revoke individual tokens by accessor (listing accessors requires sudo).
vault list -format=json auth/token/accessors | grep -o '"[^"]*"' | tr -d '"'
vault token revoke -accessor "<ACCESSOR>"

# Revoke a known token value directly (also revokes child tokens and their leases).
vault token revoke "$CI_TOKEN"

# Revoke leases created by those tokens (dynamic secrets, certificates, ...).
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"
```

## 4. Rotate the CI platform's JWT configuration

Nothing is stored in Vault for this, but rotate on the issuer side too: change the audience the
platform stamps for Vault, update `bound_audiences` in the role in the same change window, and
remove the old audience from the role after the last old JWT expired.

## 5. Remove the example artefacts

```bash
# Delete the role, the policies, the KV data, then disable the auth method
# (disabling revokes every token it issued and removes its config and roles).
vault delete auth/jwt/role/ci-deploy
vault policy delete ci-config-reader
vault policy delete jwt-login
vault kv metadata delete secret/ci/config
vault secrets disable secret/
vault auth disable jwt/
```

## 6. Verify removal

```bash
vault auth list
vault policy list
vault secrets list
```

Expected: `jwt/` is gone from `vault auth list`; the two policies are gone; `secret/` is gone. Then:

```bash
bash verify.sh || true   # reports the missing mount as [FAIL]; expected after teardown
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`; all state is discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR CI_JWT CI_TOKEN
rm -rf /tmp/jwt-demo
```

The throwaway demo private key lived only in `/tmp/jwt-demo` and is deleted with that directory.
