# AWS secrets engine — rotation and revocation

**Every command below is destructive by design.** Run them deliberately against the intended Vault target, confirm `VAULT_ADDR` and `VAULT_TOKEN` first, and remember that revoking a lease or deleting a role on the dev server does not revoke anything already issued by a real AWS account.

```bash
# Check where you are pointing before running anything destructive.
echo "$VAULT_ADDR"
vault status
```

Relative paths such as `@config/role-assumed-role.json` are relative to this `secrets/aws/` folder.

## 1. Rotate credentials

### Rotate the Vault root credential (the IAM user key pair Vault uses)

```bash
vault write -f aws/config/rotate-root
```

- Generates a fresh access key pair for the IAM user configured in `aws/config/root` and stores it inside Vault. Afterwards the secret key is known only to Vault.
- The IAM user must have exactly one access key for this to work; delete any extra keys first.
- This is a real AWS API call. Only run it against the account configured in `aws/config/root`.

### Rotate a workload's credentials

There is nothing to rotate in place: every `aws/creds/<role>` read issues a new STS session. The rotation knobs are the TTLs:

```bash
# Re-apply the role payload to shorten the STS lifetime, then revoke the old lease(s).
vault write aws/roles/app-readonly @config/role-assumed-role.json
vault lease revoke -prefix aws/creds/app-readonly
```

### Rotate the Vault IAM user's policy or the target role's permissions

Edit `config/vault-iam-permissions.json` / `config/target-role-permissions.json` with your IAM tooling. Vault needs no restart; the next `aws/creds` call uses the updated permissions.

## 2. Revoke leases

List leases without printing credentials:

```bash
vault list sys/leases/lookup/aws/creds/app-readonly 2>/dev/null || true
```

Revoke one lease or every lease under a prefix:

```bash
# Revoke a single lease (the lease ID is returned alongside the credentials).
vault lease revoke "<LEASE_ID>"

# Revoke every lease issued by the app-readonly role.
vault lease revoke -prefix aws/creds/app-readonly
```

What revocation actually does per credential type:

| Credential type | Effect of `vault lease revoke` |
| --- | --- |
| `assumed_role`, `federation_token`, `session_token` | Removes the lease from Vault. The AWS session stays valid until its own TTL expires — no early revocation exists on the AWS side, which is why `max_sts_ttl` is 1h. |
| `iam_user` | Vault deletes the IAM user and its access key in AWS (when AWS is configured). |

## 3. Revoke tokens

```bash
# Revoke the application token issued in the walkthrough by value or by accessor.
vault token revoke "$APP_TOKEN"
# or, without holding the token value:
vault token revoke -accessor "<TOKEN_ACCESSOR>"

# Revoking a token also revokes the leases it created (use -mode=orphan only
# when you deliberately want child tokens and leases to survive).
vault token revoke "$APP_TOKEN"
```

## 4. Remove the role, mount and policy

```bash
# Delete the role definitions (stops new credentials for them).
vault delete aws/roles/app-readonly
vault delete aws/roles/app-iam-user

# Disabling the mount removes its configuration (aws/config/*, roles, leases).
vault secrets disable aws/

# Delete the application policy.
vault policy delete aws-creds-app

# Remove the local token file from the walkthrough.
rm -f /tmp/aws-app-token
```

Outside Vault, when you are done with a sandbox account, also delete the Vault IAM user and its access key in AWS.

## 5. Verify removal

```bash
# The aws/ mount should be gone.
vault secrets list | grep -c '^aws/' || true        # expect 0

# The policy should no longer be listed.
vault policy list | grep -c '^aws-creds-app$' || true   # expect 0

# The application token should be invalid.
vault token lookup "$APP_TOKEN" 2>&1 || true            # expect "Code: 403 ... invalid token"
```

Expected results: zero matches for the mount and policy, and a 403 / "invalid token" error for the application token. Any remaining entry means a step above was skipped or ran against a different `VAULT_ADDR`.
