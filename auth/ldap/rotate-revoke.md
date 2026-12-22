# ldap — rotate, revoke and tear down

Every command below is destructive or security-relevant by design. Run Vault commands with an
operator token (root on a throwaway dev server, or a policy granting LDAP auth management paths).
Nothing here prints the bind password, user passwords or Vault tokens.

## 1. Rotate the bind password (`bindpass`)

The bind account is the only long-lived Vault-side credential for this method. Rotate it in the
directory first, then re-write the full config with the new password. The config write performs
a live connect + bind, so run it where Vault can reach the directory; it fails if the new
password is not yet valid at the directory.

```bash
# 1. Change the password of <LDAP_BIND_DN> in the directory (or via your directory tooling).
# 2. Re-write the whole config with the new secret expanded from an env var on stdin.
export LDAP_BIND_PASSWORD="<LDAP_BIND_PASSWORD>"   # new value, from your secrets manager
vault write auth/ldap/config - <<EOF
{
  "url": "<LDAP_URL>",
  "userdn": "<LDAP_USER_DN>",
  "userattr": "uid",
  "binddn": "<LDAP_BIND_DN>",
  "bindpass": "$LDAP_BIND_PASSWORD",
  "groupdn": "<LDAP_GROUP_DN>",
  "groupattr": "cn",
  "groupfilter": "(|(memberUid={{.Username}})(member={{.UserDN}})(uniqueMember={{.UserDN}}))",
  "insecure_tls": false,
  "starttls": false,
  "connection_timeout": "30s",
  "request_timeout": "90s",
  "dereference_aliases": "never",
  "token_ttl": "30m",
  "token_max_ttl": "4h",
  "token_type": "service"
}
EOF
unset LDAP_BIND_PASSWORD

# 3. Read back safe fields only (the API returns bindpass empty by design; binddn is not printed).
vault read -format=json auth/ldap/config \
  | grep -E '"(url|userdn|userattr|groupdn|groupattr|groupfilter|token_ttl|token_max_ttl|token_type)"'

# 4. Confirm with a real login (needs the directory): vault login -method=ldap username=alice
```

Self-service variant: `vault write -f auth/ldap/config/rotate-root` asks Vault to generate a new
password for the bind account in the directory. It only works where the bind account is allowed to
change **its own** password (many AD setups and least-privilege service accounts are not) and
depends on the directory supporting the password-modify operation over LDAP. Re-writing
`auth/ldap/config` (above) is the portable, directory-agnostic path.

Every config re-write must include the full field set: fields omitted from the payload fall back
to defaults (for example an omitted `token_ttl` reverts to `1h`, an omitted `certificate` clears
the CA).

## 2. Rotate TLS material

```bash
# New directory CA (e.g. CA rollover) or new client certificate for mutual TLS: re-write the
# affected fields together with the rest of the config (same heredoc as above), e.g.
#   "certificate": "<LDAP_CA_PEM>"
#   "client_tls_cert": "...", "client_tls_key": "..."
# then confirm: vault login -method=ldap username=alice
```

Keep `insecure_tls = false`; never "fix" a TLS error by disabling verification.

## 3. Rotate group / user mappings

```bash
# Change which policies a directory group receives.
vault write auth/ldap/groups/vault-readonly policies="ldap-readonly-app"

# Point a user at a different mapping (or remove the explicit mapping).
vault write auth/ldap/users/alice groups="vault-readonly"
vault delete auth/ldap/users/alice

# Retire a mapping entirely: users in that directory group lose the policy at their next login.
vault delete auth/ldap/groups/vault-readonly
```

Mapping changes apply to new logins only; already-issued tokens keep their policies until expiry
or revocation.

## 4. Revoke tokens and leases

```bash
# Check which login path minted a token: `vault token lookup` shows `path`
# (normally auth/ldap/login/<username>). Revoke every token issued through the mount's
# login path (root / sudo on the path). -mode=path replaces the older -prefix flag on Vault 1.15+.
vault token revoke -mode=path "auth/ldap/login"
# Older CLIs: vault token revoke -prefix "auth/ldap/login/"

# One user's tokens: revoke that path (all tokens minted for alice through the mount).
vault token revoke -mode=path "auth/ldap/login/alice"

# Or revoke individual tokens by accessor (listing accessors requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | grep -o '"[^"]*"' | tr -d '"'
vault token revoke -accessor "<ACCESSOR>"

# Revoke a known token value directly (also revokes child tokens and their leases).
vault token revoke "$TOKEN"

# Revoke leases created by those tokens (dynamic secrets, certificates, ...).
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"
```

## 5. Remove mappings, policies and the mount

```bash
# Delete the mappings, the policies and the KV data, then disable the auth method.
# Disabling the mount revokes every token it issued and removes its config, groups and users.
vault delete auth/ldap/users/alice
vault delete auth/ldap/groups/vault-readonly
vault policy delete ldap-readonly-app
vault policy delete ldap-admin
vault kv metadata delete secret/team/app/config
vault secrets disable secret/
vault auth disable ldap/
```

If you also created an Identity external group for the directory group, delete it too:

```bash
vault delete identity/group/name/vault-readonly
```

## 6. Verify removal

```bash
vault auth list
vault policy list
vault secrets list
vault list auth/ldap/groups 2>/dev/null || echo "ldap mount gone: no group mappings left"
```

Expected: `ldap/` is gone from `vault auth list`; `ldap-readonly-app` and `ldap-admin` are gone
from `vault policy list`; `secret/` is gone. Then:

```bash
bash verify.sh || true   # reports the missing mount as [FAIL]; expected after teardown
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`; all state is discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR LDAP_BIND_PASSWORD VAULT_LDAP_PASSWORD
```

Also rotate the bind password at the directory after any suspected exposure: the bind account's
search rights over `userdn`/`groupdn` are the credential to protect. Tokens already issued stay
valid until their TTL unless revoked by path/accessor or the mount is disabled.
