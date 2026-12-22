# Azure auth method — log in to Vault with Microsoft Entra ID managed-identity JWTs

- **Vault edition:** Vault Community Edition (OSS). Everything in this folder uses only OSS features; no paid edition is required.
- **Minimum Vault version:** Vault 1.15+ for the CLI commands shown here (`vault login -method=azure`, `vault auth tune`, `vault write -f .../rotate-root`). The Azure auth method itself shipped in Vault 0.11; older releases may not accept the `auth/azure/role` collection path exactly as documented or may lack root rotation, so 1.15+ is the tested baseline.

## What it is

The Azure auth method lets a workload running in Microsoft Azure exchange its **managed identity**
for a Vault token, without storing any static Vault credential on the machine. The workload asks the
Azure instance metadata service for a short-lived Microsoft Entra ID (formerly Azure AD) JWT and
posts it to `auth/azure/login`. Vault validates the JWT against the configured tenant, checks the
identity against the role's bindings (service principal object ID or group object ID, optionally
plus subscription, resource group, location or scale set), and returns a Vault token carrying the
role's policies and TTLs.

Vault itself needs an app registration (`client_id` / `client_secret`) to call Azure Resource
Manager and read metadata about the VM or VM scale set when a role uses those additional bindings.

## When to use it / When NOT to use it

**Use it when:**

- Workloads run on Azure VMs or VM scale sets with a managed identity (system-assigned or
  user-assigned) and need Vault tokens with no static secret on disk.
- You want to bind a Vault role to a specific Azure identity (service principal object ID), or to
  an Entra ID group, and optionally restrict by subscription, resource group, location or scale set.
- You need a cloud-native, short-lived credential flow that fits the same pattern as
  [`../aws/README.md`](../aws/README.md), [`../gcp/README.md`](../gcp/README.md) and
  [`../cert/README.md`](../cert/README.md).

**Do NOT use it when:**

- The workload runs outside Azure or has no managed identity — there is no JWT for Vault to
  validate. Use [`../approle/README.md`](../approle/README.md), [`../kubernetes/README.md`](../kubernetes/README.md)
  or [`../jwt/README.md`](../jwt/README.md) instead.
- You only need human interactive login — use [`../oidc/README.md`](../oidc/README.md) or
  [`../ldap/README.md`](../ldap/README.md).
- You want to use Azure RBAC roles directly as the login boundary — this method authenticates the
  *managed identity*, not a human; role bindings are Vault-side configuration.
- You cannot grant Vault's app registration the Azure read permissions needed for the extra
  bindings you selected — either drop those bindings (bind only service principal IDs) or pick a
  different auth method.

## How it works

1. **Login request:** the workload obtains a JWT from the Azure instance metadata service scoped to
   the resource configured on the mount (default `https://management.azure.com/`) and sends it with
   the Vault role name to `auth/azure/login`.
2. **JWT validation:** Vault verifies the token signature and claims against the configured
   `tenant_id` and `resource` (audience).
3. **Role binding checks:** Vault compares the JWT's service principal object ID (or group object
   IDs) with `bound_service_principal_ids` / `bound_group_ids`, and — when configured — checks
   `bound_subscription_ids`, `bound_resource_groups`, `bound_locations` and `bound_scale_sets`
   against Azure Resource Manager using Vault's app registration credentials.
4. **Token issuance:** on success Vault returns a token with `token_policies` (plus `default`),
   `token_ttl` (1h) and `token_max_ttl` (4h). On failure it returns an authentication error and no
   token.

```
 Azure VM / VMSS                       Vault (auth/azure/)                Microsoft Entra ID / ARM
 ┌────────────────────┐   JWT + role   ┌──────────────────────────┐       ┌────────────────────────┐
 │ managed identity   │ ─────────────▶ │ POST auth/azure/login    │       │ validate JWT signature │
 │ IMDS :169.254.169.254│              │ 1. verify JWT (tenant,   │ ────▶ │ read VM/VMSS metadata  │
 └────────────────────┘                │    resource/audience)    │ ◀──── │ (only if bound_* extra │
                                       │ 2. match role bindings   │       │  constraints are used) │
                                       │ 3. issue token 1h / 4h   │       └────────────────────────┘
                                       └────────────┬─────────────┘
                                                    ▼
                                       Vault token (policies: default, azure-login)
```

| Piece | Purpose |
| --- | --- |
| `auth/azure/config` | `tenant_id`, Vault's `client_id`/`client_secret`, `resource` (audience), `environment`. |
| `auth/azure/role/<name>` | Bindings (`bound_service_principal_ids` or `bound_group_ids`, optional extra `bound_*`) plus `token_policies`, `token_ttl`, `token_max_ttl`. |
| `auth/azure/login` | Login endpoint the workload posts its JWT to. |
| `auth/azure/rotate-root` | Rotates the client secret Vault stores for its own app registration. |
| `auth/azure/role` | List endpoint (note the singular collection path). |

## Prerequisites

- **Vault edition:** any OSS Vault server, version 1.15+.
- **Dev server enough?** For Steps 1–5 and 7–8 of the walkthrough, yes: `vault server -dev`
  (in-memory, local development only) is enough to write policies, enable and tune the mount, write
  config and roles, and run the verification script. A dev server has no TLS and no persistent
  storage, so never use it for anything real.
- **For a successful login (Step 6)** you need an Azure tenant and subscription you own:
  - an Entra ID app registration (service principal) for Vault, with a client secret, and the
    matching tenant ID and client ID;
  - a VM or VM scale set with a managed identity; its service principal **object ID** (not the
    application/client ID);
  - the Azure read permissions on Vault's app registration that match the role bindings:
    `Microsoft.Compute/virtualMachines/*/read` for `vm_name`, `Microsoft.Compute/virtualMachineScaleSets/*/read`
    for `vmss_name` and scale-set checks, and `Microsoft.ManagedIdentity/userAssignedIdentities/*/read`
    for user-assigned identities in flexible scale-set mode;
  - network reachability from Vault to Entra ID and Azure Resource Manager;
  - `vault` CLI 1.15+ on the workload.
- **Do not** run the login step against real Azure from this repository's examples without owning
  the tenant — it is clearly marked as requiring a cloud environment you control.

## Step-by-step walkthrough

The full copy-paste walkthrough is in [`examples/basic/README.md`](examples/basic/README.md). In
short:

1. Start an in-memory dev server (`vault server -dev -dev-listen-address="127.0.0.1:8200"`),
   export `VAULT_ADDR`, `VAULT_TOKEN="<ROOT_TOKEN>"` and keep the root token in `ROOT_TOKEN`.
2. Write the policies `azure-login` (login only) and `azure-admin` (manage roles/config) from
   [`policies/`](policies/).
3. Enable and tune the mount with explicit TTLs:
   `vault auth enable azure` then
   `vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h azure/`.
4. Configure the mount with placeholders:

   ```bash
   vault write auth/azure/config \
     tenant_id="<AZURE_TENANT_ID>" \
     client_id="<AZURE_CLIENT_ID>" \
     client_secret="<CLIENT_SECRET>" \
     resource="https://management.azure.com/" \
     environment="AzurePublicCloud"
   ```

5. Create the role with explicit TTLs:

   ```bash
   vault write auth/azure/role/dev-role \
     bound_service_principal_ids="<SP_OBJECT_ID>" \
     token_policies="azure-login" \
     token_ttl=1h \
     token_max_ttl=4h
   ```

6. From an Azure workload with the bound managed identity (requires Azure), unset `VAULT_TOKEN`
   first so the environment variable does not override the new login, then:

   ```bash
   unset VAULT_TOKEN
   vault login -method=azure role="dev-role"
   ```

   The raw API form is
   `vault write -field=token auth/azure/login role="dev-role" jwt="<MSI_JWT>"`, adding
   `subscription_id`, `resource_group_name` and `vm_name` (or `vmss_name`) when the role uses the
   extra bindings.
7. Re-export the operator token (`export VAULT_TOKEN="$ROOT_TOKEN"`), run the read-only
   [`verify.sh`](verify.sh), then follow [`rotate-revoke.md`](rotate-revoke.md).

Config payloads are in [`config/config-payload.json`](config/config-payload.json) and
[`config/role-dev.json`](config/role-dev.json).

## Verification

Run the read-only script from this folder with `VAULT_ADDR` and `VAULT_TOKEN` set to the operator
token (the dev root token in the example):

```bash
bash verify.sh
```

It never prints secret values. It reports `[OK]` / `[FAIL]` lines for:

- Vault status (initialized, sealed, version, HA mode);
- presence of the `azure-login` and `azure-admin` policies;
- the `azure/` auth mount and its tune (default and max lease TTLs);
- selected non-secret config fields (`tenant_id`, `resource`, `environment`, `client_id`);
- the role name `dev-role` via `vault list auth/azure/role` and its binding and TTL metadata;
- the current token's lookup metadata and capability probes for `auth/azure/login` and
  `auth/azure/role/dev-role`.

It ends with `All auth/azure checks completed.` If the config has not been written it prints
`[SKIP]` for that section instead of failing.

Manual spot checks:

```bash
vault read auth/azure/role/dev-role          # bindings, token_ttl 1h, token_max_ttl 4h
vault list auth/azure/role                   # keys: [dev-role]
vault read sys/auth/azure/tune               # default_lease_ttl 1h, max_lease_ttl 4h
```

## Rotation and revocation

All commands are in [`rotate-revoke.md`](rotate-revoke.md):

- **Revoke tokens:** `vault token revoke -prefix "auth/azure/login"` (or by accessor from
  `vault list -format=json auth/token/accessors`).
- **Rotate Vault's client secret:** create a new secret in Entra ID, rewrite `auth/azure/config`
  with `client_secret="<NEW_CLIENT_SECRET>"`, delete the old secret; or, when Vault manages the root
  credential, `vault write -f auth/azure/rotate-root` (needs `Application.ReadWrite.All`
  (Application) on Vault's app registration).
- **Rebind the role:** rewrite `auth/azure/role/dev-role` with the new
  `bound_service_principal_ids="<NEW_SP_OBJECT_ID>"` or `bound_group_ids`.
- **Remove:** `vault delete auth/azure/role/dev-role`, `vault delete auth/azure/config`,
  `vault auth disable azure/`, `vault policy delete azure-login azure-admin`.
- **Tear down the dev server:** `Ctrl+C` in Terminal 1, then
  `unset VAULT_ADDR VAULT_TOKEN ROOT_TOKEN` and `rm -f ~/.vault-token`.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Login fails with an audience/resource mismatch | The JWT was requested for a different resource than the mount's `resource` | Request the managed-identity token for `https://management.azure.com/` (URL-encode it as `resource=https%3A%2F%2Fmanagement.azure.com%2F`) or change `resource` in `auth/azure/config` to match. |
| Login fails with a tenant mismatch or token validation error | `tenant_id` in the mount config is not the tenant issuing the managed-identity token | Copy the tenant ID from the Entra ID tenant that owns the VM/VMSS identity. |
| Login fails with a binding error (service principal not allowed) | `bound_service_principal_ids` holds the application/client ID or a different identity's object ID | Use the managed identity's service principal **object ID**; `az vm identity show` / `az vmss identity show` or the managed identity's overview page shows it. |
| Login fails when `bound_resource_groups` / `bound_locations` / `bound_subscription_ids` are set | The login call is missing `subscription_id`, `resource_group_name` and `vm_name`/`vmss_name`, or Vault cannot read the resource | Pass the metadata parameters at login and grant Vault's app registration the required Azure read permissions (see Prerequisites). |
| Vault returns an authorization error calling Azure APIs | Vault's app registration lacks permissions, or the client secret expired | Grant the read role assignments listed above; rotate `client_secret` in Entra ID and update `auth/azure/config`. |
| `Error enabling: ...` or login fails because Vault cannot reach Azure | No outbound network from Vault to Entra ID / Azure Resource Manager, or wrong `environment` | Allow egress, and set `environment` to `AzurePublicCloud`, `AzureUSGovernmentCloud`, `AzureChinaCloud` or `AzureGermanCloud` as appropriate. |
| Role write rejected because both or neither binding is set | `bound_service_principal_ids` and `bound_group_ids` are mutually exclusive and exactly one is required | Supply exactly one of them. |
| `vault list auth/azure/roles` returns an error or empty result | The list path for this method is singular | Use `vault list auth/azure/role`. |
| Token only has the `default` policy | The role's `token_policies` was written without `azure-login`, or a different role matched | Write `token_policies="azure-login"` on the role; check `vault read auth/azure/role/dev-role`. |
| `vault login -method=azure` succeeds but later commands still use the root token | `VAULT_TOKEN` is still exported and takes precedence over the token helper | `unset VAULT_TOKEN` before logging in; re-export `export VAULT_TOKEN="$ROOT_TOKEN"` to return to the operator token. |

## Security notes

- **Least privilege on the role:** bind exact managed-identity object IDs (or one group), never a
  broad group that includes unrelated workloads. Attach only the workload policy plus
  `azure-login`; for example `token_policies="azure-login,app-read-config"`.
- **Default deny:** the `azure-login` policy grants only `create`/`update` on `auth/azure/login`.
  The `azure-admin` policy is for operators and should not be attached to workload roles.
- **Short TTLs everywhere:** mount `default_lease_ttl=1h` / `max_lease_ttl=4h`, role `token_ttl=1h`
  / `token_max_ttl=4h`. Workloads should re-authenticate with a fresh managed-identity JWT rather
  than hold long-lived tokens.
- **Protect Vault's app registration.** The `client_secret` in `auth/azure/config` lets Vault read
  VM metadata; keep it in a secret manager, rotate it on a schedule, and grant only the read
  permissions required by the role bindings you actually use.
- **Prefer user-assigned managed identities for ephemeral workloads** so the identity is not
  recreated with each VM/VMSS and can be pre-bound in roles.
- **Use a dedicated Entra ID group for binding when possible** (`bound_group_ids`) so identity
  membership can be managed centrally, and audit group membership.
- **TLS:** always talk to Vault over TLS in real deployments; the dev server example is plain HTTP
  and in-memory only.
- **Audit:** enable an audit device so login attempts and token issuance are recorded; see
  [`../../operations/audit/README.md`](../../operations/audit/README.md). Harden the server per
  [`../../operations/hardening/README.md`](../../operations/hardening/README.md).
- **Never print or commit** the `client_secret`, JWTs, or issued tokens. `verify.sh` and the
  commands in this folder only read metadata and non-secret fields.
- **Revoke promptly:** after changing bindings or rotating the secret, revoke existing tokens with
  `vault token revoke -prefix "auth/azure/login"`.

## Related

- [`examples/basic/README.md`](examples/basic/README.md) — full copy-paste walkthrough on a dev
  server, with the login step marked as requiring Azure.
- [`verify.sh`](verify.sh) — read-only verification script.
- [`rotate-revoke.md`](rotate-revoke.md) — rotation, revocation and teardown commands.
- [`policies/azure-login.hcl`](policies/azure-login.hcl) and
  [`policies/azure-admin.hcl`](policies/azure-admin.hcl) — least-privilege policies.
- [`config/config-payload.json`](config/config-payload.json) and
  [`config/role-dev.json`](config/role-dev.json) — JSON equivalents of the config and role writes.
- Other cloud workload identity methods: [`../aws/README.md`](../aws/README.md),
  [`../gcp/README.md`](../gcp/README.md), [`../cert/README.md`](../cert/README.md),
  [`../kubernetes/README.md`](../kubernetes/README.md), [`../jwt/README.md`](../jwt/README.md).
- [`../../secrets/azure/README.md`](../../secrets/azure/README.md) — dynamic Azure credentials
  issued by Vault (the complementary half of the pattern).
- [`../../secrets/identity/README.md`](../../secrets/identity/README.md) — entity and alias
  concepts behind external auth methods.
- [`../../integrations/vault-agent/README.md`](../../integrations/vault-agent/README.md) — running
  auto-auth on Azure workloads.
- [`../../vault-core/README.md`](../../vault-core/README.md) — tokens, leases, policies and tuning
  basics.
- [`../../use-cases/common/C1.14-lease-renew-revoke-basics.md`](../../use-cases/common/C1.14-lease-renew-revoke-basics.md)
  and [`../../use-cases/common/C1.15-token-policy-troubleshooting.md`](../../use-cases/common/C1.15-token-policy-troubleshooting.md)
  — lease lifecycle and token/policy troubleshooting.
- [`../../operations/audit/README.md`](../../operations/audit/README.md) and
  [`../../operations/hardening/README.md`](../../operations/hardening/README.md) — audit devices
  and server hardening.
