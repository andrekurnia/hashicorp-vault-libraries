# auth/userpass — rotate, revoke and tear down

Every command below is destructive by design. Run them deliberately with an operator token
(the dev root token in the local walkthrough). Export `VAULT_ADDR` first; `VAULT_TOKEN` must hold
`userpass-admin` or root.

## 1. Revoke tokens issued through userpass

```bash
# List token accessors (requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke by accessor — no need to know the token value.
vault token revoke -accessor "<ACCESSOR>"

# Revoke one token value directly.
vault token revoke "$ALICE_TOKEN"

# Revoke every token minted by alice's login path (all her sessions, immediately).
vault token revoke -prefix "auth/userpass/login/alice"
```

Changing or resetting a password does **not** invalidate tokens that were already issued. After a
password rotation, revoke the existing tokens as shown above.

## 2. Rotate a user's password

As the operator (rewrites the user entry, keeps policies and TTLs):

```bash
vault write auth/userpass/users/alice \
  password="<NEW_USER_PASSWORD>" \
  token_policies="userpass-login" \
  token_ttl=1h \
  token_max_ttl=4h
```

Or as alice, self-service (requires only `update` on `auth/userpass/users/alice/password`):

```bash
vault write auth/userpass/users/alice/password password="<NEW_USER_PASSWORD>"
```

Verify the metadata afterwards (Vault never returns the password):

```bash
vault read auth/userpass/users/alice
```

## 3. Rotate an accessor / policy set

```bash
# Change which policies the user receives on next login (existing tokens keep old policies).
vault write auth/userpass/users/alice/policies token_policies="userpass-login,app-read-config"
vault read auth/userpass/users/alice
```

Then revoke alice's existing tokens (section 1) so the next login picks up the new policy set.

## 4. Remove a user

```bash
vault delete auth/userpass/users/alice

# Confirm the user is gone; existing tokens for that user must still be revoked separately
# if you did not use `-prefix` in section 1.
vault list auth/userpass/users
```

## 5. Disable the mount

Disabling the auth method deletes every user entry and revokes all tokens and leases issued by it.

```bash
vault auth disable userpass/

# Confirm the mount is gone.
vault auth list
```

## 6. Delete the policies

```bash
vault policy delete userpass-login
vault policy delete userpass-admin

# Confirm.
vault policy list
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because storage is in memory, all
users, policies, tokens and leases are discarded with the process. In the working shell:

```bash
# Drop the dev token from the working shell.
unset VAULT_ADDR VAULT_TOKEN ROOT_TOKEN
```

If `vault login` stored alice's token in the local token helper (`~/.vault-token`), remove it:

```bash
rm -f ~/.vault-token
```

If you want to revoke that stored token before deleting the file, use
`vault token revoke -prefix "auth/userpass/login/alice"` from section 1 with an operator token.
