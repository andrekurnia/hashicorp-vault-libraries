# auth/gcp — rotate, revoke and tear down

Every command below is destructive or changes trust by design. Run them deliberately with an
operator token (the dev root token in the local walkthrough). Export `VAULT_ADDR` first;
`VAULT_TOKEN` must hold `gcp-admin` or root.

## 1. Rotate the service-account key Vault stores in auth/gcp/config

When `auth/gcp/config` was configured with `credentials=@<GCP_CREDS_FILE>`, Vault can replace that
key with a new key it generates and keeps secret. The service account needs permission to create
and delete its own keys (`iam.serviceAccountKeys.create`, `iam.serviceAccountKeys.delete`).

```bash
vault write -f auth/gcp/config/rotate-root
```

The new private key is never shown to the operator. Verify the mount is still readable and that
logins still work:

```bash
vault read -format=json auth/gcp/config | grep -E '"(iam_alias|gce_alias)"'
```

If Vault uses Application Default Credentials (running on GCE/GKE with a service account), there
is no key stored in Vault to rotate: rotate the node's service account or attached service account
in GCP instead.

## 2. Rotate the service account bound to a role

Issue (or designate) the new service account, then edit the IAM role's list in place:

```bash
# Add the new service account and remove the old one in one call.
vault write auth/gcp/role/dev-role/service-accounts \
  add="<NEW_GCP_SA_EMAIL>" \
  remove="<OLD_GCP_SA_EMAIL>"

# Or rewrite the whole role (also works for GCE-type roles).
vault write auth/gcp/role/dev-role \
  type=iam \
  bound_service_accounts="<NEW_GCP_SA_EMAIL>" \
  token_policies="gcp-login" \
  token_ttl=1h \
  token_max_ttl=4h \
  max_jwt_exp=15m

vault read auth/gcp/role/dev-role
```

Tokens already issued keep working until they expire or are revoked (section 3); revoke them
before disabling the old service account.

## 3. Revoke tokens issued through GCP auth

```bash
# List token accessors (requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke by accessor — no need to know the token value.
vault token revoke -accessor "<ACCESSOR>"

# Revoke every token minted by the GCP auth mount, immediately.
vault token revoke -prefix "auth/gcp/login"
```

## 4. Remove roles

```bash
vault delete auth/gcp/role/dev-role
# If you created the GCE example role as well:
vault delete auth/gcp/role/dev-gce-role

vault list auth/gcp/roles
```

## 5. Disable the mount

Disabling the auth method removes all roles and the mount configuration (including any stored
service-account key) and revokes every token the mount issued.

```bash
vault auth disable gcp/

# Confirm the mount is gone.
vault auth list
```

## 6. Delete the policies

```bash
vault policy delete gcp-login
vault policy delete gcp-admin

# Confirm.
vault policy list
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because storage is in memory, all
roles, configuration, policies and tokens are discarded with the process. In the working shell:

```bash
unset VAULT_ADDR VAULT_TOKEN ROOT_TOKEN
```

If `vault login -method=gcp` stored a token in the CLI token helper (`~/.vault-token`), remove it:

```bash
rm -f ~/.vault-token
```

Finally, if you created a throwaway service-account key file for the lab, delete it in your GCP
project and remove the local copy (it is a real credential):

```bash
rm -f "<GCP_CREDS_FILE>"
```
