# Namespaces — basic multi-tenant walkthrough (Vault Enterprise)

Ordered runbook that provisions one tenant namespace in Vault Enterprise, gives it its own mounts, policies, auth methods, users, and quotas, and demonstrates isolation from the root namespace and from other tenants.

> **Scope and safety:** commands are templates for a Vault Enterprise cluster you own. Nothing here was run against a live cluster. Creating a namespace is additive, but `vault namespace delete` removes the namespace and everything in it. `VAULT_ADDR` and `VAULT_NAMESPACE` decide where each command lands — read them before running any block.

## Prerequisites

- Vault Enterprise cluster with `Namespaces` in `vault read sys/license/status` features (recommended 1.11+; chroot listeners need 1.15+).
- Enterprise `vault` CLI matching your cluster version, and `jq` optional.
- Two terminals for clarity: Terminal A is the **root-namespace operator** (root token or root-namespace operator token); Terminal B is the **tenant** (tenant admin login inside the namespace).
- Placeholders ready: `<VAULT_ADDR>`, `<ROOT_TOKEN>`, `<TENANT_ADMIN_PASSWORD>`, `<APP_USERNAME>`, `<APP_PASSWORD>`.
- Optional local practice: `vault server -dev` with an Enterprise binary and license is an in-memory, local development only sandbox that supports namespaces. Never use it for anything you need to keep.

## Step 1 — Set up the root-namespace operator context (Terminal A)

```bash
# Terminal A: root namespace operator
export VAULT_ADDR="<VAULT_ADDR>"
export VAULT_CACERT="<CA_CERT_PATH>"
export VAULT_TOKEN="<ROOT_TOKEN>"
unset VAULT_NAMESPACE   # root namespace

vault status -format=json | jq '{initialized, sealed, version}'
vault read -format=json sys/license/status | jq '.data.features'
vault namespace list
```

Confirm the feature list includes `Namespaces`. `vault namespace list` prints existing namespaces (an empty list or just the root marker is expected on a fresh Enterprise cluster).

## Step 2 — (Optional) Use a least-privilege root-namespace operator token

```bash
# Write the root-namespace operator policy and mint a short-lived token (TTL 1h)
vault policy write root-namespace-admin ../../policies/root-namespace-admin.hcl
vault token create \
  -policy=root-namespace-admin \
  -ttl=1h \
  -renewable=false \
  -display-name=namespace-operator
export VAULT_TOKEN="<OPERATOR_TOKEN_FROM_OUTPUT>"
```

This policy can manage `sys/namespaces/*` and quotas only. It cannot read tenant secrets and carries no `sudo` on cluster endpoints.

## Step 3 — Create the tenant namespace with metadata

```bash
vault namespace create -custom-metadata=owner="<TENANT_OWNER>" tenant-a/
vault namespace lookup tenant-a/
vault namespace list -detailed
```

API equivalent using `config/namespace-payload.json`:

```bash
curl --silent --request POST \
  --header "X-Vault-Token: $VAULT_TOKEN" \
  --data @../../config/namespace-payload.json \
  "$VAULT_ADDR/v1/sys/namespaces/tenant-a" | jq '{path: .data.path, id: .data.id, metadata: .data.custom_metadata}'
```

Custom metadata is for humans and automation; it is not a security boundary.

## Step 4 — Enter the tenant namespace and mount KV v2 with explicit TTLs

Every command that should act inside `tenant-a` is prefixed with `VAULT_NAMESPACE=tenant-a`. The same targeting works with the `-namespace=tenant-a` flag or the `X-Vault-Namespace: tenant-a` HTTP header.

```bash
# Mount KV v2 inside tenant-a with explicit lease TTLs
VAULT_NAMESPACE=tenant-a vault secrets enable -path=secret -version=2 \
  -default-lease-ttl=1h -max-lease-ttl=24h kv

# Seed an application secret inside the tenant namespace
VAULT_NAMESPACE=tenant-a vault kv put secret/app/config \
  username="<APP_USERNAME>" \
  password="<APP_PASSWORD>"

# Confirm where the mount lives: present in tenant-a, absent from the root namespace
VAULT_NAMESPACE=tenant-a vault secrets list
vault secrets list | grep -q '^secret/' && echo "unexpected: secret/ in root" || echo "expected: secret/ not in root namespace"
```

## Step 5 — Write namespace-relative policies inside the tenant

```bash
VAULT_NAMESPACE=tenant-a vault policy write tenant-admin ../../policies/tenant-admin.hcl
VAULT_NAMESPACE=tenant-a vault policy write tenant-app ../../policies/tenant-app.hcl
VAULT_NAMESPACE=tenant-a vault policy list
```

Policies written in the root namespace are not visible inside `tenant-a`. The two policies here are namespace-relative: `tenant-admin` delegates administration of the tenant's own mounts, auth methods, policies, leases, quotas, and audit devices; `tenant-app` grants read-only access to `secret/data/app/*` plus KV metadata under `secret/metadata/app/*`.

## Step 6 — Enable tenant auth methods and identities with explicit TTLs

```bash
# userpass for tenant administrators (token_ttl=1h, token_max_ttl=8h)
VAULT_NAMESPACE=tenant-a vault auth enable -path=userpass userpass
VAULT_NAMESPACE=tenant-a vault auth tune \
  -default-lease-ttl=1h -max-lease-ttl=8h userpass/
VAULT_NAMESPACE=tenant-a vault write auth/userpass/users/tenant-admin \
  password="<TENANT_ADMIN_PASSWORD>" \
  token_policies="tenant-admin" \
  token_ttl=1h \
  token_max_ttl=8h

# approle for tenant applications (token_ttl=1h, token_max_ttl=4h)
VAULT_NAMESPACE=tenant-a vault auth enable -path=approle approle
VAULT_NAMESPACE=tenant-a vault auth tune \
  -default-lease-ttl=1h -max-lease-ttl=4h approle/
VAULT_NAMESPACE=tenant-a vault write auth/approle/role/app \
  token_policies="tenant-app" \
  token_ttl=1h \
  token_max_ttl=4h \
  secret_id_num_uses=5 \
  secret_id_ttl=30m \
  token_num_uses=1

VAULT_NAMESPACE=tenant-a vault auth list
```

The equivalent one-shot provisioning is `config/tenant-setup.sh` (it also writes the root policy and creates the quotas from Step 7, and never prints the password).

## Step 7 — Create per-tenant quotas from the root namespace

```bash
# Terminal A: root namespace
vault write sys/quotas/rate-limit/tenant-a-rate \
  path="tenant-a/" rate=100 interval="1s" block_interval="5s"

vault write sys/quotas/lease-count/tenant-a-leases \
  path="tenant-a/" max_leases=1000

# Read back the quotas
vault read sys/quotas/rate-limit/tenant-a-rate
vault read sys/quotas/lease-count/tenant-a-leases
vault list sys/quotas/rate-limit
vault list sys/quotas/lease-count
```

API equivalents live in `config/tenant-quota-rate-limit.json` and `config/tenant-quota-lease-count.json` (`POST /v1/sys/quotas/rate-limit/tenant-a-rate` and `POST /v1/sys/quotas/lease-count/tenant-a-leases`). Quotas target the namespace path `tenant-a/`; non-global quotas are not inherited by child namespaces, and quotas cannot be created or modified from a parent or sibling namespace.

## Step 8 — Log in as the tenant admin inside the namespace (Terminal B)

```bash
# Terminal B: tenant administrator
export VAULT_ADDR="<VAULT_ADDR>"
export VAULT_CACERT="<CA_CERT_PATH>"
export VAULT_NAMESPACE="tenant-a"
unset VAULT_TOKEN

vault login -method=userpass username="tenant-admin"
# Prompted for the password: <TENANT_ADMIN_PASSWORD>
```

The token issued by this login belongs to `tenant-a`. Check what the tenant admin can and cannot do:

```bash
# Inside the namespace (allowed by tenant-admin): list mounts and policies
vault secrets list
vault policy list

# From the root namespace with the tenant token (denied: token is namespace-scoped)
VAULT_NAMESPACE="" vault secrets list || echo "expected: tenant token denied in the root namespace"

# A child namespace can exist only if granted sys/namespaces/* (not in tenant-admin)
vault namespace create tenant-a-sub/ || echo "expected: tenant-admin has no sys/namespaces grant"
```

## Step 9 — Prove the application path and least privilege

Still in Terminal B (tenant admin), issue an AppRole credential and log in as the app. Do not print the secret ID:

```bash
# Tenant admin: read role_id and create a secret_id (single-use by TTL policy)
export ROLE_ID="$(vault read -field=role_id auth/approle/role/app/role-id)"
umask 077
vault write -f -format=json auth/approle/role/app/secret-id > app-secret-id.json
export SECRET_ID="$(jq -r '.data.secret_id' app-secret-id.json)"
rm -f app-secret-id.json

# Log in as the app inside the tenant namespace
export APP_TOKEN="$(VAULT_NAMESPACE=tenant-a vault write -field=token auth/approle/login role_id="$ROLE_ID" secret_id="$SECRET_ID")"
export VAULT_TOKEN="$APP_TOKEN"

# Read: allowed, and read only the field names (never print secret values)
vault kv get -format=json secret/app/config | jq '.data.data | keys'

# Write: denied because tenant-app only grants read on secret/data/app/*
vault kv put secret/app/config note="<NOTE_PLACEHOLDER>" || echo "expected: tenant-app cannot write"
```

`tenant-app` also grants `auth/token/lookup-self` and `auth/token/renew-self` so the application can renew its 1h token up to its 4h max TTL.

## Step 10 — Show the same request through the HTTP API header

```bash
# Tenant token + X-Vault-Namespace header. Print only the HTTP status code,
# not the response body, so secret values never reach the terminal history.
curl --silent --output /dev/null --write-out '%{http_code}\n' \
  --header "X-Vault-Namespace: tenant-a" \
  --header "X-Vault-Token: $VAULT_TOKEN" \
  "$VAULT_ADDR/v1/secret/data/app/config"

# Same token without the namespace header: addressed to root -> 403
curl --silent --output /dev/null --write-out '%{http_code}\n' \
  --header "X-Vault-Token: $VAULT_TOKEN" \
  "$VAULT_ADDR/v1/secret/data/app/config"
```

With a chroot listener (`config/vault-chroot-listener.hcl`, Vault Enterprise 1.15+), clients would dial that listener's port and omit the header entirely; every request on that port resolves inside the pinned namespace.

## Step 11 — Run the read-only verification script

```bash
# Terminal A (root namespace), from this directory
bash ../../verify.sh

# Tenant-scoped checks
VAULT_NAMESPACE=tenant-a bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) only reads health, license features, namespace metadata, mounts, policies, quotas, and token capabilities. It never reads secret values and never prints passwords or tokens.

## Step 12 — Rotate, revoke, or tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md) for passwords, AppRole secret IDs, tokens, leases, policies, quotas, and full namespace deletion. Typical teardown after practice:

```bash
# Terminal A: root namespace
vault delete sys/quotas/rate-limit/tenant-a-rate
vault delete sys/quotas/lease-count/tenant-a-leases
vault namespace delete tenant-a/     # deletes everything inside tenant-a
vault namespace list
```

## What just happened

- **Isolation is per namespace.** `tenant-a/secret/`, `tenant-a/auth/*`, and `tenant-a`'s policies exist only inside `tenant-a`. The root namespace's listing never showed them, and a tenant token is rejected when it addresses the root namespace.
- **The operator context decides everything.** In Terminal A, `VAULT_NAMESPACE` was unset (root); in Terminal B it was `tenant-a`. A missing or stale `VAULT_NAMESPACE` is the most common cause of "missing" resources or "permission denied".
- **Explicit TTLs bound the blast radius.** KV mount: `default_lease_ttl=1h`, `max_lease_ttl=24h`. Tenant admin user: `token_ttl=1h`, `token_max_ttl=8h`. AppRole: `token_ttl=1h`, `token_max_ttl=4h`, `secret_id_ttl=30m`, `secret_id_num_uses=5`, `token_num_uses=1`.
- **Quotas are per-namespace guardrails.** `tenant-a-rate` allows 100 requests per second with a 5 second block interval; `tenant-a-leases` caps dynamic-secret leases inside the namespace at 1000. Non-global quotas are not inherited by child namespaces.
- **Delegation is real control.** `tenant-admin` can create mounts, auth methods, and policies inside the tenant, so a tenant admin can grant their own users access to tenant data. Only delegate namespaces to parties trusted with that data. Deleting the namespace deletes all of it, and only root-namespace operators with `sys/namespaces/*` can do that.

## Version notes to confirm

- Chroot namespace listeners (`chroot_namespace` in a `listener` stanza) require Vault Enterprise 1.15+.
- Parent-namespace identity group policies affecting child namespace entities (RGPs) are documented for 1.15.0+, 1.14.4+, and 1.13.8+.
- Audit visibility across namespaces has varied between releases; verify on your version whether a root-namespace audit device captures all namespace requests and what a tenant sees in its own `sys/audit`.
- Root-namespace tokens and restricted `sys/` endpoints remain root-namespace only; changes to that behavior are announced in Vault release notes, so confirm before relying on cross-namespace admin tokens.
