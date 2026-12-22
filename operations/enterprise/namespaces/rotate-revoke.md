# Namespaces — rotation and revocation (Vault Enterprise)

Templates for rotating tenant credentials, revoking tokens and leases inside a namespace, removing policies and quotas, and deleting a tenant namespace. Nothing here was executed against a live cluster. Remember: `VAULT_NAMESPACE` (or `-namespace`, or `X-Vault-Namespace`) decides which namespace a command acts in, and root-namespace operations need a root-namespace token.

## 1. Rotate tenant user and AppRole credentials

All of these run inside the tenant namespace.

```bash
# Rotate the tenant admin password (old password stops working immediately).
# Keep the same explicit TTLs and policy binding on the user.
VAULT_NAMESPACE=tenant-a vault write auth/userpass/users/tenant-admin \
  password="<NEW_TENANT_ADMIN_PASSWORD>" \
  token_policies="tenant-admin" \
  token_ttl=1h \
  token_max_ttl=8h

# Mint a fresh AppRole secret_id for the tenant app and destroy old accessors.
VAULT_NAMESPACE=tenant-a vault write -f -format=json auth/approle/role/app/secret-id > app-secret-id.json
# Read .data.secret_id_accessor from the file without printing secret_id, then:
VAULT_NAMESPACE=tenant-a vault write auth/approle/role/app/secret-id-accessor/destroy \
  secret_id_accessor="<OLD_SECRET_ID_ACCESSOR>"
rm -f app-secret-id.json

# List existing secret_id accessors for the role (accessor IDs only, not secrets)
VAULT_NAMESPACE=tenant-a vault list auth/approle/role/app/secret-id
```

Existing AppRole secret IDs expire on their own after `secret_id_ttl=30m` or after `secret_id_num_uses=5` uses. Tokens issued by login expire after `token_ttl=1h` up to `token_max_ttl=4h`. To invalidate every AppRole credential at once, delete the role (`VAULT_NAMESPACE=tenant-a vault delete auth/approle/role/app`) or disable the auth mount (`VAULT_NAMESPACE=tenant-a vault auth disable approle/`).

## 2. Revoke tenant tokens

```bash
# List accessors of tokens issued inside tenant-a (needs token accessor access in that namespace)
VAULT_NAMESPACE=tenant-a vault list -format=json auth/token/accessors | jq -r '.data.keys[]' | head -n 5

# Revoke by accessor inside the namespace
VAULT_NAMESPACE=tenant-a vault token revoke -accessor "<ACCESSOR>"

# Revoke a token value directly (in the namespace that owns it)
VAULT_NAMESPACE=tenant-a vault token revoke "<TENANT_TOKEN>"
```

A tenant token only exists in its namespace; revoking it from the root namespace will not find it. Use the tenant namespace context.

## 3. Revoke leases

```bash
# Revoke every lease under a dynamic-secrets mount inside the namespace
VAULT_NAMESPACE=tenant-a vault lease revoke -prefix database/

# Revoke a single lease by ID
VAULT_NAMESPACE=tenant-a vault lease revoke "<LEASE_ID>"
```

KV v2 secrets do not create leases; lease revocation matters for dynamic engines (database, AWS/GCP/Azure, PKI, and similar) mounted inside the tenant.

## 4. Remove tenant policies and mounts

```bash
# Policies inside the namespace
VAULT_NAMESPACE=tenant-a vault policy delete tenant-app
VAULT_NAMESPACE=tenant-a vault policy delete tenant-admin

# Demo mount inside the namespace (destroys all data under tenant-a/secret/)
VAULT_NAMESPACE=tenant-a vault secrets disable secret/

# Auth mounts inside the namespace (disabling removes all users/roles in them)
VAULT_NAMESPACE=tenant-a vault auth disable approle/
VAULT_NAMESPACE=tenant-a vault auth disable userpass/
```

## 5. Delete per-tenant quotas

Quotas for `path="tenant-a/"` are managed from the root namespace.

```bash
# Root namespace operator context
unset VAULT_NAMESPACE
vault delete sys/quotas/rate-limit/tenant-a-rate
vault delete sys/quotas/lease-count/tenant-a-leases
vault list sys/quotas/rate-limit
vault list sys/quotas/lease-count
```

Quotas that belong to a parent or sibling namespace cannot be deleted; delete these from the namespace that owns the tenant path.

## 6. Remove the namespace (destructive)

`vault namespace delete tenant-a/` deletes the namespace and everything inside it: mounts, secrets, auth methods, policies, tokens, entities, and quotas scoped to it. Take a Vault snapshot first if you need the data.

```bash
# Root namespace, with a token holding sys/namespaces/* (for example root-namespace-admin)
unset VAULT_NAMESPACE
vault namespace lookup tenant-a/          # confirm you are deleting the right tenant
vault namespace delete tenant-a/          # deletes the namespace and its contents
```

## 7. Remove root-namespace operator artefacts

```bash
# Root namespace
vault policy delete root-namespace-admin
vault token revoke -accessor "<OPERATOR_TOKEN_ACCESSOR>"
```

## 8. Verify removal

```bash
# Namespace gone
vault namespace list
vault namespace lookup tenant-a/ || echo "namespace tenant-a removed"

# Quotas gone
vault list sys/quotas/rate-limit || true
vault list sys/quotas/lease-count || true

# Root policy gone
vault policy list | grep -qx root-namespace-admin && echo "still present" || echo "root-namespace-admin removed"

# Read-only verification script
bash verify.sh || true
```

Also delete local artefacts such as `app-secret-id.json` and remove any tenant tokens or passwords from CI variables and shell history.
