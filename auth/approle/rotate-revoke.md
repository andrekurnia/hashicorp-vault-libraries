# approle — rotate, revoke and tear down

Every command below is destructive by design. Run them with an operator token (root on a throwaway
dev server, or a policy granting the AppRole management paths). Nothing here prints SecretID or
token values; where a value is needed, commands read it from an already-exported shell variable.

## 1. Rotate SecretIDs

```bash
# Issue a new SecretID, response-wrapped so it is not exposed in plaintext.
vault write -wrap-ttl=120s -f -field=wrapping_token auth/approle/role/app/secret-id > /tmp/new-wrap-token
chmod 600 /tmp/new-wrap-token

# Deliver the wrapping token to the app; the app unwraps it once:
#   vault unwrap -field=secret_id "<WRAPPING_TOKEN>"

# List outstanding SecretID accessors for the role (handles only).
vault list auth/approle/role/app/secret-id

# Destroy the old SecretID by accessor — no SecretID value required.
vault write auth/approle/role/app/secret-id-accessor/destroy secret_id_accessor="<OLD_ACCESSOR>"

# Or destroy by value when you hold it in a variable (never paste the literal value).
vault write auth/approle/role/app/secret-id/destroy secret_id="$SECRET_ID"

# Clean up expired SecretID accessors so the list stays auditable.
# POST auth/approle/tidy/secret-id returns immediately; progress is logged server-side.
vault write -f auth/approle/tidy/secret-id
```

With `secret_id_num_uses=1` and `secret_id_ttl=5m`, SecretIDs are single-use and short-lived; the
rotate step is simply "issue a new one per login, destroy what is still listed".

## 2. Rotate the RoleID

The RoleID is an identifier, not a secret, but rotating it invalidates every copy you previously
distributed. Updating it replaces the value in place: the old RoleID stops matching role `app`
immediately.

```bash
# Set a new RoleID value (custom value; must be unique and non-empty).
vault write auth/approle/role/app/role-id role_id="<NEW_ROLE_ID>"

# Confirm the role now answers with the new RoleID (compare by hash/prefix, not by printing).
vault read -field=role_id auth/approle/role/app/role-id | wc -c

# Redeploy the app with the new RoleID and a freshly issued SecretID.
```

If you prefer Vault-generated random RoleIDs, delete and recreate the role with the same
configuration: `vault delete auth/approle/role/app` followed by the create command from
[`examples/basic/README.md`](examples/basic/README.md). Existing tokens remain valid until revoked.

## 3. Rotate the role limits (token TTL / policies / SecretID rules)

```bash
# Re-apply the role payload after editing config/approle-role-app.json.
vault write auth/approle/role/app - < config/approle-role-app.json
vault read auth/approle/role/app | grep -E 'token_ttl|token_max_ttl|token_policies|secret_id'
```

Role changes only affect future logins and SecretID generation; already-issued tokens keep their
old TTLs until they expire or are revoked.

## 4. Revoke tokens and leases

```bash
# Revoke tokens by accessor (list accessors requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | grep -o '"[^"]*"' | tr -d '"'
vault token revoke -accessor "<ACCESSOR>"

# Revoke a known token value directly (revokes its children and leases too).
vault token revoke "$APP_TOKEN"

# Revoke every token issued through AppRole logins (root / sudo on the path).
# -mode=path replaces the old -prefix flag on Vault 1.15+.
vault token revoke -mode=path "auth/approle/login"
# Older CLIs: vault token revoke -prefix "auth/approle/login/"

# Dynamic secrets leased by those tokens: revoke by lease ID or by prefix.
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"
```

## 5. Remove the example artefacts

```bash
# Delete the role, then the policies.
vault delete auth/approle/role/app
vault policy delete app-read-config
vault policy delete approle-login
vault policy delete secret-id-delivery

# KV data (metadata and all versions) and the mount.
vault kv metadata delete secret/app/config
vault secrets disable secret/

# Disable the auth method: revokes all tokens issued by it and removes its roles and SecretIDs.
vault auth disable approle/
```

## 6. Verify removal

```bash
vault auth list
vault policy list
vault secrets list
```

Expected: `approle/` is no longer in `vault auth list`; the three policies are gone; `secret/` is
gone. Then confirm with the read-only script (it now reports the missing mount as `[FAIL]`, which is
expected after teardown):

```bash
bash verify.sh || true
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`; all state is discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR ROLE_ID SECRET_ID WRAPPING_TOKEN APP_TOKEN SID_ACCESSOR
rm -f /tmp/orchestrator-token /tmp/wrap-token /tmp/new-wrap-token /tmp/secret-id /tmp/app-token /tmp/secret-id-response.json
```
