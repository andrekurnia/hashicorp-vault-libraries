# auth/aws — rotate, revoke and tear down

Every command below is destructive or changes trust by design. Run them deliberately with an
operator token (the dev root token in the local walkthrough). Export `VAULT_ADDR` first;
`VAULT_TOKEN` must hold `aws-admin` or root.

## 1. Revoke tokens issued through AWS auth

```bash
# List token accessors (requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke by accessor — no need to know the token value.
vault token revoke -accessor "<ACCESSOR>"

# Revoke every token minted by the AWS auth mount, immediately.
vault token revoke -prefix "auth/aws/login"
```

## 2. Rotate the bound AWS principal

The workload's real credential is its AWS identity (role, instance profile, user). To move a role
to a different principal without deleting it:

```bash
vault write auth/aws/role/dev-role \
  auth_type=iam \
  bound_iam_principal_arn="arn:aws:iam::<AWS_ACCOUNT_ID>:role/<NEW_ROLE_NAME>" \
  token_policies="aws-login" \
  token_ttl=1h \
  token_max_ttl=4h
```

Notes:

- `auth_type` is **immutable** on an existing role; to change between `iam` and `ec2`, delete the
  role and create it again.
- Changing `resolve_aws_unique_ids` from `true` to `false` on an existing role is rejected; delete
  and recreate the role if you really need that.
- Tokens already issued keep the old role settings until they expire or are revoked (section 1).

Verify:

```bash
vault read auth/aws/role/dev-role
```

## 3. Rotate the X-Vault-AWS-IAM-Server-ID header value

```bash
vault write auth/aws/config/client iam_server_id_header_value="<NEW_VAULT_DNS_NAME>"

# Clients must now send the new header_value= on login.
vault login -method=aws header_value="<NEW_VAULT_DNS_NAME>" role=dev-role
```

## 4. Rotate static AWS credentials (only if Vault stores them in config/client)

When `auth/aws/config/client` holds static `access_key`/`secret_key`, Vault can rotate the access
key for the IAM user it owns. Requirements: Vault's access key must be the **only** access key on
that IAM user, and Vault must have IAM permissions to create and delete its own access keys.

```bash
vault write -f auth/aws/config/rotate-root
# Returns the new access_key id; the new secret key is never shown to the operator.
```

Verify the config still reads (no secret key is returned):

```bash
vault read -format=json auth/aws/config/client | grep -E '"(iam_server_id_header_value|access_key)"'
```

If Vault uses an EC2 instance role or environment credentials instead of static keys, rotate that
role's credentials in AWS (for example re-key the IAM user or replace the instance profile) and
restart or re-authenticate the Vault process so it picks up the new credentials.

## 5. Remove cross-account STS configuration (if any)

```bash
vault delete auth/aws/config/sts/<AWS_ACCOUNT_ID>
vault list auth/aws/config/sts
```

## 6. Remove roles and client configuration

```bash
# Remove one role.
vault delete auth/aws/role/dev-role
vault list auth/aws/roles

# Remove stored client settings (static credentials, server ID header, custom endpoints).
vault delete auth/aws/config/client
```

## 7. Disable the mount

Disabling the auth method deletes every role, identity access-list entry and STS configuration,
and revokes all tokens issued by the mount.

```bash
vault auth disable aws/

# Confirm the mount is gone.
vault auth list
```

## 8. Delete the policies

```bash
vault policy delete aws-login
vault policy delete aws-admin

# Confirm.
vault policy list
```

## 9. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because storage is in memory, all
roles, configuration, policies and tokens are discarded with the process. In the working shell:

```bash
unset VAULT_ADDR VAULT_TOKEN ROOT_TOKEN
```

If `vault login -method=aws` stored a token in the CLI token helper (`~/.vault-token`), remove it:

```bash
rm -f ~/.vault-token
```
