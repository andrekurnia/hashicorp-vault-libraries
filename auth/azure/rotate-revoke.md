# auth/azure — rotation, revocation and teardown

Run these from the same shell that ran the example (`VAULT_ADDR` set, operator token exported as
`VAULT_TOKEN`, and for the dev server `ROOT_TOKEN` holding the root token). Every command is safe
to repeat; commands with `<PLACEHOLDER>` values need real values from the tenant you own.

## 1. Revoke tokens issued through Azure login

List token accessors and revoke the ones created by this mount (never print the tokens themselves):

```bash
vault list -format=json auth/token/accessors | jq -r '.[]' | head -n 20
```

Revoke one token by its accessor (find it with `vault token lookup -accessor "<ACCESSOR>"`; Azure
logins show a display name starting with `azure-`):

```bash
vault token revoke -accessor "<ACCESSOR>"
```

Revoke every token whose parent was created by an Azure login (bulk, useful after an incident):

```bash
vault token revoke -prefix "auth/azure/login"
```

A revoked workload must request a fresh managed-identity JWT and log in again.

## 2. Rotate Vault's client secret (the app registration stored in config)

The client secret Vault uses to call Azure APIs lives in the tenant, not in Vault, so rotation
starts in Microsoft Entra ID. Create a new client secret for Vault's app registration, then update
the mount config:

```bash
vault write auth/azure/config \
  tenant_id="<AZURE_TENANT_ID>" \
  client_id="<AZURE_CLIENT_ID>" \
  client_secret="<NEW_CLIENT_SECRET>" \
  resource="https://management.azure.com/" \
  environment="AzurePublicCloud"
```

Then delete the old secret in Entra ID. Existing workload tokens stay valid until they expire;
new logins immediately use the new secret.

If Vault itself created and stores the root credential (passwordless bootstrap with an app
registration Vault manages), rotate it in place:

```bash
vault write -f auth/azure/rotate-root
```

This requires the app registration used by Vault to hold the `Application.ReadWrite.All`
(Application) permission. `vault read auth/azure/config` never shows the secret value; confirm the
client ID is unchanged.

## 3. Rotate the bound managed identity or group

When the workload moves to a new managed identity, update the role. Rewrite the role with the new
service principal object ID (or group object ID):

```bash
vault write auth/azure/role/dev-role \
  bound_service_principal_ids="<NEW_SP_OBJECT_ID>" \
  token_policies="azure-login" \
  token_ttl=1h \
  token_max_ttl=4h
```

To bind by group membership instead (mutually exclusive with `bound_service_principal_ids`), write
`bound_group_ids="<ENTRA_GROUP_OBJECT_ID>"` and omit the service principal IDs. Tokens minted
before the change are not revoked by updating the role; run the revoke command from section 1
after the change.

## 4. Remove roles and configuration

```bash
vault delete auth/azure/role/dev-role
vault list auth/azure/role                  # no longer lists dev-role

vault delete auth/azure/config
vault read auth/azure/config                # returns no data / 404-style empty output after delete
```

Deleting the config removes the stored tenant/client secret from Vault; delete the mount if you want
the Azure auth method gone entirely.

## 5. Disable the mount

```bash
vault auth disable azure/
vault auth list -detailed | awk 'NR==1 || /^azure\//'   # header only; mount gone
```

Disabling a mount revokes all tokens it issued and removes its roles, maps and config.

## 6. Delete the policies

```bash
vault policy delete azure-login
vault policy delete azure-admin
vault policy list
```

## 7. Stop the dev server and clean up local state

On the in-memory dev server, stop Terminal 1 with `Ctrl+C` (all data is discarded). Then clear the
shell and the token helper file:

```bash
unset VAULT_ADDR VAULT_TOKEN ROOT_TOKEN
rm -f ~/.vault-token
```

If you stored a real client secret or JWT anywhere on disk for the login step, delete those files
too and rotate the values you exposed.
