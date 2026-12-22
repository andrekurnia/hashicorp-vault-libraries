# Azure secrets engine — rotation and revocation

**Every command below is destructive by design.** Run them deliberately against the intended Vault target, confirm `VAULT_ADDR` and `VAULT_TOKEN` first, and remember that commands under "provider-configured" sections call Azure and only make sense against the non-production subscription configured in `azure/config`.

```bash
# Check where you are pointing before running anything destructive.
echo "$VAULT_ADDR"
vault status
```

Relative paths such as `@config/role-app-reader.json` are relative to this `secrets/azure/` folder.

## 1. Rotate credentials

### Rotate the Vault root credential (the Azure AD application secret)

```bash
vault write -f azure/rotate-root
```

- Generates a new client secret for the root application registration configured in `azure/config` and stores it inside Vault. Afterwards only Vault knows the new secret.
- Requires a configured engine and reachability to Azure AD. The old secret stops working.
- If the root app's secret has already expired, issue a fresh secret out of band, write `azure/config` again, and then rotate from Vault.

### Rotate workload credentials

Every `azure/creds/<role>` read creates a new temporary application/service principal, so rotation is driven by TTLs and revocation:

```bash
# Re-apply the role payload with a shorter TTL if needed, then drop existing leases.
vault write azure/roles/app-reader @config/role-app-reader.json
vault lease revoke -prefix azure/creds/app-reader
```

Lease revocation deletes the temporary application, service principal and role assignments in Azure, so the next read starts from a clean principal.

## 2. Revoke leases

```bash
# List leases for the role without printing credentials.
vault list sys/leases/lookup/azure/creds/app-reader 2>/dev/null || true

# Revoke a single lease (the lease ID is returned alongside the credentials).
vault lease revoke "<LEASE_ID>"

# Revoke every lease issued by the app-reader role.
vault lease revoke -prefix azure/creds/app-reader
```

Effect: Vault deletes the Azure AD application and service principal created for that lease together with its role assignments. Credentials stop working as soon as Azure applies the deletion.

## 3. Revoke tokens

```bash
# Revoke the application token issued in the walkthrough by value or by accessor.
vault token revoke "$APP_TOKEN"
# or, without holding the token value:
vault token revoke -accessor "<TOKEN_ACCESSOR>"
```

Revoking a token also revokes the leases it created, which triggers the Azure-side cleanup for any credentials it fetched.

## 4. Remove the role, mount and policy

```bash
# Delete the role definition (stops new credentials for it).
vault delete azure/roles/app-reader

# Disabling the mount removes azure/config, roles and any remaining leases.
vault secrets disable azure/

# Delete the application policy.
vault policy delete azure-creds-app

# Remove the local token file from the walkthrough.
rm -f /tmp/azure-app-token
```

Outside Vault, when you are done with a sandbox subscription, also delete the Azure AD application registration created for Vault and revoke any remaining credentials it holds.

## 5. Verify removal

```bash
# The azure/ mount should be gone.
vault secrets list | grep -c '^azure/' || true          # expect 0

# The policy should no longer be listed.
vault policy list | grep -c '^azure-creds-app$' || true   # expect 0

# The application token should be invalid.
vault token lookup "$APP_TOKEN" 2>&1 || true              # expect "Code: 403 ... invalid token"
```

Expected results: zero matches for the mount and policy, and a 403 / "invalid token" error for the application token. Any remaining entry means a step above was skipped or ran against a different `VAULT_ADDR`.
