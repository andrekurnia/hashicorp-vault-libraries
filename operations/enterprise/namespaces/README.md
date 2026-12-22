# Namespaces — Vault Enterprise multi-tenant isolation

**Vault Enterprise** — requires a valid Vault Enterprise license (the license feature list must include Namespaces). Namespaces are not available in Vault Community Edition, and nothing in this repository touches a live cluster. Every command is a template based on the official Vault Enterprise documentation.

- **Edition:** Vault Enterprise. Confirm with `vault read sys/license/status` and look for `Namespaces` in `data.features`.
- **Minimum Vault version:** 1.11+ recommended. Chroot namespace listeners (`chroot_namespace` in a `listener` stanza) require Vault Enterprise 1.15 or later. Cross-namespace identity group policy behavior (RGPs derived from parent group membership applying to child namespace entities) arrived in 1.15.0 / 1.14.4 / 1.13.8 — confirm behavior against your exact version.
- **Core API/CLI verified:** `sys/namespaces` API, `vault namespace create|list|lookup|patch|delete|lock|unlock`, `VAULT_NAMESPACE`, `-namespace`, `X-Vault-Namespace`, `sys/quotas/rate-limit`, `sys/quotas/lease-count`.

## What it is

A namespace is an isolated tenant inside one Vault Enterprise cluster. Each namespace has its own mount table, auth methods, ACL policies, Sentinel policies, tokens, identity entities and groups, and its own view of the `sys/` backend. Namespaces are hierarchical: the root namespace is the top-level namespace Vault starts with, and operators create child namespaces under it, and optionally grandchildren inside those.

Key facts:

- **The root namespace is special.** The root namespace is the cluster-wide namespace. Restricted `sys/` endpoints (seal, raw, replication, and similar privileged endpoints) are only callable from the root namespace or with a token from the root namespace carrying elevated permissions. A root token is valid across namespaces; a token created inside a namespace is confined to that namespace and its descendants.
- **Targeting a namespace.** Clients tell Vault which namespace a request is for with `VAULT_NAMESPACE` (environment variable), the `-namespace` CLI flag, or the `X-Vault-Namespace` HTTP header. A listener can also pin a connection to one namespace with `chroot_namespace` (Vault Enterprise 1.15+), so clients on that port never type a namespace at all.
- **Absolute vs relative paths.** Namespace prefixes can live in the request path or in the header. Calling `secret/foo` with header `X-Vault-Namespace: ns1/ns2/` is the same as calling `ns2/secret/foo` with header `X-Vault-Namespace: ns1/`. Policies are always written namespace-relative.
- **What a new namespace starts with.** Namespaces are created with their own token auth mount (`auth/token`), `cubbyhole`, `identity`, and the `sys` backend. Everything else (KV, transit, database, userpass, approle, and so on) is mounted inside the namespace by its administrator.
- **Naming rules.** Namespace names cannot contain spaces, cannot end with `/`, and cannot be the reserved strings `root`, `sys`, `audit`, `auth`, `cubbyhole`, or `identity`. The CLI examples use a trailing slash (`ns1/`), which the CLI accepts.
- **Delegation.** An operator in the root namespace can grant a tenant administrator a policy that lets them manage mounts, auth, policies, quotas and audit inside their namespace, and even create child namespaces if granted `sys/namespaces/*` inside their own namespace.

## When to use it / When NOT to use it

**Use namespaces when you need:**

- Isolation between teams, business units, or environments inside one Vault cluster, with separate policies, auth methods, mounts, and tokens.
- Delegated administration: tenant admins manage their own mounts, policies, and users without root-namespace access.
- Per-tenant guardrails: rate-limit quotas and lease-count quotas scoped to a namespace.
- A clean path layout for replication filters and sentinel policies per tenant.
- A chroot listener so an application connects to a dedicated port and is confined to its tenant namespace.

**Do NOT use namespaces when:**

- You only need policy separation inside one team — plain ACL policies are simpler.
- You need separate failure domains or separate HSM/seal boundaries — namespaces share one seal, one storage backend, and one cluster; use separate clusters instead.
- You expect namespaces to be a security boundary against a malicious root operator — anyone with the root token or root-namespace admin access can reach every namespace.
- You want per-namespace encryption keys / seal wrapping boundaries — seal wrapping is a cluster-level mechanism (see [seal-wrap](../seal-wrap/README.md)).
- You are on Vault Community Edition.
- You need many hundreds of deeply nested namespaces — check the namespace limits in the official Vault limits documentation for your version and keep the hierarchy shallow.

## How it works

```
                       root namespace (special: cluster-wide sys/ endpoints, root tokens)
                       |
                       +-- sys/namespaces/            (manage namespace tree)
                       +-- sys/quotas/rate-limit/*    (per-namespace request rate quota)
                       +-- sys/quotas/lease-count/*   (per-namespace lease quota)
                       |
                       +-- tenant-a/   <-- namespace; own mount table, auth, policies, tokens
                       |     +-- auth/userpass/   (tenant admins, token_ttl=1h, token_max_ttl=8h)
                       |     +-- auth/approle/    (tenant apps, token_ttl=1h, token_max_ttl=4h)
                       |     +-- secret/          (KV v2, default_lease_ttl=1h, max_lease_ttl=24h)
                       |     +-- sys/policies/acl/tenant-admin, tenant-app
                       |     +-- sys/audit/       (optional tenant audit devices)
                       |     +-- tenant-a-sub/    (optional child namespace)
                       |
                       +-- tenant-b/   <-- fully isolated from tenant-a
```

Request routing:

```
  Client request                       Effective namespace                Effective path
  ----------------------------------   -------------------------------    --------------------------
  VAULT_NAMESPACE=tenant-a             tenant-a                           secret/data/app/config
  vault kv get secret/app/config
  -namespace=tenant-a                  tenant-a                           sys/policies/acl/tenant-app
  X-Vault-Namespace: tenant-a          tenant-a                           auth/userpass/login/alice
  (chroot listener chroot_namespace=tenant-a on :8300)
  curl :8300/v1/secret/data/app/config -> request lands in tenant-a       secret/data/app/config
```

What is isolated inside a namespace, and what is shared:

| Component | Scope |
| :--- | :--- |
| Secret engines and their data | Per namespace; a mount in `tenant-a` does not exist in `tenant-b` or at root |
| Auth methods, users, roles, AppRoles | Per namespace |
| ACL policies, EGP/RGP Sentinel policies | Per namespace; a policy written in the root namespace does not automatically apply inside tenants |
| Tokens | Scoped to the namespace where issued (and its children); root-namespace tokens can address any namespace |
| Identity entities, groups, aliases | Per namespace, with parent-namespace groups able to influence children on recent versions |
| Rate-limit and lease-count quotas | Configured per namespace path; non-global quotas are not inherited by child namespaces |
| Seal, storage backend, license, replication topology | Cluster-wide (shared by all namespaces) |
| Audit device configuration | Managed via `sys/audit`; see the audit note below |

**Audit and namespaces.** Audit devices are managed through `sys/audit`. An audit device enabled in the root namespace records requests served by the cluster across namespaces, giving the operator a cluster-wide trail. A tenant can also enable audit devices from inside its own namespace (requests to that namespace's `sys/audit`), which lets the tenant administrator see their own namespace's activity. Exact inheritance and visibility behavior has varied across Vault Enterprise releases, so confirm it for your version before relying on it for a compliance control. Audit device configuration replicates to performance and DR secondaries; marking a device `local` keeps it off performance secondaries but it still replicates to DR secondaries.

## Prerequisites

- **License:** Vault Enterprise with `Namespaces` in `vault read sys/license/status` features.
- **Access:** a root token, or a root-namespace token bound to `policies/root-namespace-admin.hcl` (namespace and quota administration only) for the operator steps. Tenant administration happens with tokens issued inside the tenant namespace.
- **Vault CLI:** Enterprise `vault` binary matching your cluster version. `jq` optional.
- **Planning:** namespace names (no spaces, no trailing slash in the stored name, not reserved words), tenant mount paths, explicit TTLs for mounts and tokens, and quota numbers sized to your cluster capacity.
- **Nothing destructive here is automatic.** Creating a namespace does not wipe data, but deleting a namespace deletes everything inside it. The setup script only creates resources and is written for a fresh tenant name.
- **Local practice:** `vault server -dev` is an in-memory, local development only server. With an Enterprise binary and license it supports namespaces, so it is a safe sandbox for the walkthrough, but it has no persistence.

## Step-by-step walkthrough

The complete ordered runbook is in [`examples/basic/README.md`](examples/basic/README.md). Outline:

1. Confirm the license feature list includes `Namespaces`, then list existing namespaces with `vault namespace list`.
2. As the root-namespace operator, write `policies/root-namespace-admin.hcl` and create a tenant namespace with custom metadata: `vault namespace create -custom-metadata=owner="<TENANT_OWNER>" tenant-a/` (or `POST /sys/namespaces/tenant-a` with `config/namespace-payload.json`).
3. Enter the tenant namespace with `VAULT_NAMESPACE=tenant-a` (or `-namespace=tenant-a`, or the `X-Vault-Namespace: tenant-a` header) and mount KV v2 with explicit TTLs: `vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv`.
4. Write the namespace-relative tenant policies inside the namespace: `tenant-admin` from `policies/tenant-admin.hcl` and `tenant-app` from `policies/tenant-app.hcl`.
5. Enable tenant auth methods with tuned TTLs: `vault auth enable -path=userpass userpass` then `vault auth tune -default-lease-ttl=1h -max-lease-ttl=8h userpass/`; same for `approle` with `-default-lease-ttl=1h -max-lease-ttl=4h`. Create a tenant admin user (userpass, `token_ttl=1h`, `token_max_ttl=8h`, `token_policies="tenant-admin"`) and an application role (approle, `token_ttl=1h`, `token_max_ttl=4h`, `secret_id_ttl=30m`, `secret_id_num_uses=5`, `token_num_uses=1`, `token_policies="tenant-app"`).
6. From the root namespace, create per-tenant quotas targeting `path=tenant-a/`: a rate limit (`rate=100`, `interval=1s`, `block_interval=5s`) and a lease count (`max_leases=1000`).
7. Log in as the tenant admin inside the namespace and show isolation: tenant mounts and policies are invisible from the root namespace, and tenant tokens fail against sibling namespaces.

Supporting files:

- [`config/tenant-setup.sh`](config/tenant-setup.sh) — guarded, idempotent-style setup of one tenant namespace (mounts with TTLs, policies, auth with TTLs, quotas).
- [`config/namespace-payload.json`](config/namespace-payload.json) — API payload for creating a namespace with `custom_metadata`.
- [`config/tenant-quota-rate-limit.json`](config/tenant-quota-rate-limit.json) and [`config/tenant-quota-lease-count.json`](config/tenant-quota-lease-count.json) — quota API payloads.
- [`config/vault-chroot-listener.hcl`](config/vault-chroot-listener.hcl) — dedicated listener pinned to one namespace (Vault Enterprise 1.15+).
- [`policies/root-namespace-admin.hcl`](policies/root-namespace-admin.hcl) — operator policy for `sys/namespaces/*` and quota management in the root namespace.
- [`policies/tenant-admin.hcl`](policies/tenant-admin.hcl) — namespace-relative delegation policy for a tenant administrator.
- [`policies/tenant-app.hcl`](policies/tenant-app.hcl) — namespace-relative application policy for a tenant's KV v2 data.

## Verification

Run [`verify.sh`](verify.sh). It is read-only and checks, using the root-namespace context you provide:

- that the license lists Namespaces;
- `vault namespace list -detailed` (names, IDs, metadata) and `vault namespace lookup <name>/`;
- that the tenant namespace exists and its mount table contains the expected mounts with lease TTLs (`VAULT_NAMESPACE=<tenant> vault secrets list -detailed`);
- that tenant policies exist inside the tenant namespace (`VAULT_NAMESPACE=<tenant> vault policy list`);
- that rate-limit and lease-count quotas exist for the tenant path (`vault list sys/quotas/rate-limit`, `vault list sys/quotas/lease-count`, and read by name);
- capability probes for the current token against a namespace path.

It never creates, modifies, deletes, or reads secret values, and never prints passwords or tokens. Set `VAULT_NAMESPACE` to the tenant before running the tenant-scoped checks, or pass the tenant name as the first argument when the script supports it (see the script header).

## Rotation and revocation

See [`rotate-revoke.md`](rotate-revoke.md). Summary:

- **Tenant users and AppRoles:** rotate the userpass password (`vault write auth/userpass/users/<user>/password password="<NEW_PASSWORD>"` inside the namespace) or generate a new `secret_id` and revoke the old one (`vault write -f auth/approle/role/app/secret-id`; old secret IDs expire per `secret_id_ttl=30m` and `secret_id_num_uses=5`).
- **Tenant tokens:** revoke by accessor inside the namespace or let their TTL (`token_ttl=1h`, max 8h admin / 4h app) expire.
- **Leases:** revoke with `vault lease revoke -prefix <mount>/` inside the namespace.
- **Policies:** `VAULT_NAMESPACE=tenant-a vault policy delete tenant-app`.
- **Quotas:** `vault delete sys/quotas/rate-limit/tenant-a-rate` (from the root namespace).
- **Namespace removal:** `vault namespace delete tenant-a/` deletes the namespace and everything inside it. Export or back up anything you need first.

## Troubleshooting

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| `No namespace named ...` or `namespace not found` | Typo in `VAULT_NAMESPACE` / `-namespace` / header, or the namespace was never created | Run `vault namespace list` and `vault namespace lookup <name>/` from the root namespace; names are case-sensitive and cannot contain spaces |
| `permission denied` writing policies or enabling mounts for a tenant | Policy or mount was attempted in the root namespace, or the tenant admin user lacks the `tenant-admin` policy | Prefix with `VAULT_NAMESPACE=<tenant>` (or `-namespace=<tenant>`), and confirm the user's `token_policies` includes `tenant-admin` inside that namespace |
| Tenant token gets `permission denied` on another namespace's path | Tokens are scoped to the namespace where they were issued (and its children) | Log in inside the target namespace or have the root-namespace operator issue a token there; do not reuse tenant tokens across siblings |
| `vault login` succeeds but subsequent commands target the root namespace | `VAULT_NAMESPACE` was not set before login, or was unset between commands | Export `VAULT_NAMESPACE=<tenant>` in the same shell for login and follow-up commands; verify with `vault token lookup -format=json` and check the namespace in the token metadata |
| `vault namespace create` rejects a name | Names cannot contain spaces, cannot end with `/` in the stored name, and cannot be reserved strings (`root`, `sys`, `audit`, `auth`, `cubbyhole`, `identity`) | Choose a different tenant name; the CLI tolerates a trailing slash in the argument but the name itself must be valid |
| Quota write fails with an error about parent/sibling namespace | Quotas cannot be created or modified from a parent or sibling namespace for a path that belongs to another namespace, and a non-global quota is not inherited by child namespaces | Create the quota from the root namespace with `path="<tenant>/"` (or from the owning namespace for its own sub-paths); use `inheritable=true` only on namespace-scoped quotas when you want children included |
| Requests return HTTP 429 or `quota exceeded` for a tenant | Rate-limit quota reached for `path=<tenant>/` (or its `block_interval` is active) | This is the quota working. Raise `rate` deliberately, shorten `block_interval`, or ask the tenant to slow down; check the quota with `vault read sys/quotas/rate-limit/<name>` |
| Dynamic secrets fail because `lease count quota exceeded` | Lease-count quota `max_leases` reached for the tenant path | Revoke unused leases (`vault lease revoke -prefix <mount>/` inside the namespace) or raise `max_leases` after checking cluster capacity |
| Root-namespace tokens or `sys/replication/*` calls fail from a tenant namespace | Restricted `sys/` endpoints only work from the root namespace or with a root-namespace token carrying elevated permissions | Run cluster-wide operations from the root namespace with a root-namespace operator token |
| Tenant admin cannot create child namespaces | The tenant-admin policy in this repo intentionally omits `sys/namespaces/*` | If delegated sub-tenancy is required, add a namespace-relative policy granting `sys/namespaces/*` to that tenant admin and document the deeper hierarchy |

## Security notes

- **The root namespace is the trust anchor.** Anyone holding the root token, or a root-namespace policy that grants `sudo` on cluster endpoints, can reach every namespace. Treat root-namespace access as cluster-admin.
- **Tenant administration is full control of that tenant.** The `tenant-admin` policy lets a tenant manage mounts, auth methods, ACL policies, and audit inside its namespace, which means a tenant admin can also grant themselves read access to the tenant's own secrets. That is inherent to delegation; only delegate namespaces to parties you trust with that tenant's data.
- **Least privilege for applications.** `tenant-app` only grants read on `secret/data/app/*` and read/list on `secret/metadata/app/*` inside its own namespace. Mounts carry explicit TTLs (`default_lease_ttl=1h`, `max_lease_ttl=24h`) and tokens are short-lived (`token_ttl=1h`, `token_max_ttl=4h`), with AppRole `secret_id_ttl=30m`, `secret_id_num_uses=5`, `token_num_uses=1`.
- **Quotas are guardrails, not billing.** Rate-limit and lease-count quotas protect the shared cluster from one tenant exhausting request capacity or dynamic-secret leases. They do not isolate CPU, memory, or storage.
- **Namespaces share one seal and one storage backend.** A cluster-wide compromise or seal-key compromise affects every namespace. For hard isolation between parties, use separate clusters.
- **Chroot listeners narrow client exposure.** With `chroot_namespace` (Vault Enterprise 1.15+), requests arriving on that listener are resolved inside the pinned namespace, so clients cannot address other namespaces even if they send a namespace header. Put the chroot listener behind its own TLS certificate and network policy.
- **Audit across tenants.** Keep a root-namespace audit device for the cluster-wide trail, and consider per-tenant audit devices so tenant admins can self-serve their own audit review. Confirm inheritance/visibility behavior on your version, and remember `local` audit devices do not replicate to performance secondaries.
- **Avoid deep hierarchies.** Deeply nested namespaces complicate policy review, path addressing, and troubleshooting. Prefer one level unless there is a clear sub-tenancy need.

## Related

- [Seal-wrap and HSM](../seal-wrap/README.md) — cluster-level seal key protection; namespaces share the cluster seal.
- [Sentinel](../sentinel/README.md) — EGP and RGP policies are per namespace and can enforce tenant guardrails.
- [DR replication](../dr-replication/README.md) and [performance replication](../performance-replication/README.md) — namespace state replicates with the cluster; path filters can exclude namespaces per secondary.
- [Transform](../../../secrets/enterprise/transform/README.md) and [KMIP](../../../secrets/enterprise/kmip/README.md) — Enterprise secret engines that can be mounted inside a tenant namespace.
- [Namespaces example](examples/basic/README.md)
- [Verification script](verify.sh)
- [Rotation and revocation](rotate-revoke.md)
- [Vault core basics](../../../vault-core/README.md)
