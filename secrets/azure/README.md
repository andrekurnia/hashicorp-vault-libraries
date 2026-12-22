# Azure secrets engine — short-lived Azure service principal credentials

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ (the `azure` secrets engine is bundled with Vault in every supported release)

## What it is

The `azure` secrets engine dynamically creates an Azure AD application and service principal for each lease, assigns it the Azure RBAC roles named in the Vault role, and returns that service principal's `client_id` and `client_secret`. When the lease expires or is revoked, Vault deletes the application, its service principal and the role assignments.

Vault itself authenticates to Azure with a single root credential: an existing Azure AD application registration (`tenant_id`, `client_id`, `client_secret`) plus the target `subscription_id`. That root credential lives only in `azure/config` and can be rotated with `vault write -f azure/rotate-root`.

## When to use it / When NOT to use it

**Use it when**

- An application or CI job outside Azure needs on-demand Azure access scoped to one resource group (or narrower) with automatic cleanup.
- You want one Vault role per workload with explicit `ttl` / `max_ttl`, so credentials expire on their own.
- You are replacing long-lived service principal secrets stored in configuration.

**Do not use it when**

- The workload runs on Azure compute that can use managed identities (system- or user-assigned). Managed identity needs no stored secret and no extra Vault hop.
- The Vault server cannot reach Azure AD / Azure Resource Manager endpoints; role creation and credential issuance both call Azure.
- You only need a static, long-lived service principal — that is not a dynamic credential and is not what this engine provides.
- You need Azure managed identities or Azure KMS auto-unseal — those are separate mechanisms, not this secrets engine.

## How it works

```
 application ──(Vault token, policy azure-creds-app)──► Vault: GET azure/creds/app-reader
                                                          │
                                            role: azure_roles = [Reader @ resource group]
                                            ttl 1h / max_ttl 2h
                                                          ▼
                                  Azure AD: create app + service principal
                                  Azure RBAC: assign role on scope
                                                          │
                    ◄── client_id + client_secret, lease TTL = min(role ttl, mount max)
```

- `azure/config` holds the root credential Vault uses to talk to Azure AD and Azure RBAC.
- `azure/roles/<name>` names the Azure role definitions (`role_name` + `scope` pairs) and the TTL bounds.
- Each `azure/creds/<name>` read (a `GET`, hence `read` capability) creates a fresh application/secret and returns it under a lease; lease expiry or revocation tears the application down.

## Prerequisites

- Vault OSS 1.15+; `vault` CLI on `PATH`; `jq` optional.
- A throwaway `vault server -dev` instance is enough for the local steps (mount, policy, scoped token, capability checks).
- Configuring the engine requires a **non-production** Azure subscription and an Azure AD application registration for Vault that may:
  - create and delete application registrations and service principals, and
  - create role assignments on the scopes named in the role (for example Owner or User Access Administrator on the target resource group).
- Outbound HTTPS from Vault to Azure AD and Azure Resource Manager.
- Note: unlike the AWS engine, writing `azure/roles/<name>` validates every `role_name` and `scope` against Azure, and reading a role requires a configured engine. On a dev server without `azure/config`, the role steps will fail; they are shown as a provider-configured reference section in the walkthrough.

## Step-by-step walkthrough

Full copy-paste steps are in [`examples/basic/README.md`](examples/basic/README.md). In summary, from the repository root:

```bash
# 1. Application policy: read one role's credentials only
vault policy write azure-creds-app secrets/azure/policies/azure-creds-app.hcl

# 2. Enable the engine with explicit mount TTL bounds
vault secrets enable -path=azure -default-lease-ttl=1h -max-lease-ttl=24h azure

# 3. (Provider-configured, not on dev) root credential + role
vault write azure/config @secrets/azure/config/config-root.json
vault write azure/roles/app-reader @secrets/azure/config/role-app-reader.json

# 4. Mint a narrowly scoped token and check capabilities
vault token create -policy=azure-creds-app -ttl=15m -display-name=azure-creds-app -field=token
```

Files used:

- [`policies/azure-creds-app.hcl`](policies/azure-creds-app.hcl) — application policy, single path, `read` only.
- [`config/config-root.json`](config/config-root.json) — placeholder payload for `azure/config` (`subscription_id`, `tenant_id`, `client_id`, `client_secret`, `environment`, `root_password_ttl`).
- [`config/role-app-reader.json`](config/role-app-reader.json) — `azure_roles` JSON string (Reader on one resource group) with `ttl` 1h / `max_ttl` 2h.

## Verification

[`verify.sh`](verify.sh) is read-only and never prints a client secret, credential lease or token value:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash secrets/azure/verify.sh
```

Expected output shape on the local walkthrough (no Azure config):

```
== Azure secrets engine mount ==
[OK] azure/ mount present
Path    Type    Accessor    Default TTL   Max TTL   ...
azure/  azure   azure_xxxx  1h            24h       ...
== Root config metadata (client_secret is never returned) ==
[INFO] azure/config not configured (expected on the local walkthrough; needs a non-production Azure subscription)
== Capability probes for current token ==
  azure/creds/app-reader       -> [read]
  azure/roles/app-reader       -> deny
All azure checks completed.
```

Once `azure/config` exists, the script also prints role metadata: `ttl`, `max_ttl`, `explicit_max_ttl` and the `azure_roles` assignments.

## Rotation and revocation

- **Rotate root credential:** `vault write -f azure/rotate-root` generates a new client secret for the root application registration; afterwards only Vault knows it. It requires a configured engine and reaches Azure AD.
- **Rotate workload credentials:** every `azure/creds/<role>` read creates a new service principal; set shorter `ttl`/`max_ttl` and revoke old leases to force replacement.
- **Revoke leases:** `vault lease revoke <LEASE_ID>` or `vault lease revoke -prefix azure/creds/app-reader` deletes the temporary application, service principal and role assignments in Azure.
- **Remove everything:** `vault delete azure/roles/app-reader`, `vault secrets disable azure/`, `vault policy delete azure-creds-app`, `vault token revoke`.

All destructive commands with expected results are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Role write fails with an Azure authorization error | Root application cannot create applications/service principals or role assignments | Grant the root app permission to manage app registrations and role assignments on the target scope |
| Role write fails with "role definition not found" / lookup error | `role_name` or `scope` in `azure_roles` does not exist in the subscription, or Vault cannot reach Azure | Check the JSON string in `config/role-app-reader.json`, the subscription id, and network reachability |
| `vault read azure/roles/app-reader` errors before first role is written | Engine has no `azure/config`; role reads need the configured client | Write `azure/config` first (provider-configured reference step) |
| `permission denied` reading `azure/creds/app-reader` | Token lacks the policy or the policy names a different role | `vault token capabilities azure/creds/app-reader` with the app token — expect `[read]` |
| Role write rejected: TTL order | `ttl` > `max_ttl` (or above `explicit_max_ttl`) | Keep `ttl` <= `max_ttl` and both within the mount's `max_lease_ttl` |
| Credentials stop working right after issuance | The temporary service principal lacks the RBAC role at the scope, or Azure RBAC propagation is still in progress | Verify the `azure_roles` scope and role name; allow a short propagation window |
| `rotate-root` fails | Root app secret expired or app lacks permission to add credentials to itself | Re-issue a client secret for the root app and write `azure/config` again |

## Security notes

- **Root credential is the crown jewel.** It can create and delete Azure AD applications and assign RBAC roles. Keep it in `azure/config` only, rotate it with `rotate-root`, and give the root app the narrowest RBAC scope that still lets it assign roles.
- **Scope roles to resource groups, not subscriptions.** `azure_roles` in the example grants `Reader` on one resource group; avoid subscription-wide scopes.
- **Short TTLs and cleanup.** The example role is `ttl` 1h / `max_ttl` 2h under a 24h mount ceiling. Because revocation deletes the service principal and its role assignments, lease hygiene directly reduces Azure-side residue.
- **One policy, one path.** The app policy grants `read` on `azure/creds/app-reader` and nothing else — no role edits, no config reads, no `rotate-root`.
- **Every issuance is auditable.** Route Vault audit logs to your SIEM; credential responses are HMAC'd by default.
- **Read-only verification.** `verify.sh` reads role/config metadata and capabilities only; `azure/creds/*` is never called there.

## Related

- [`../aws/README.md`](../aws/README.md) and [`../gcp/README.md`](../gcp/README.md) — equivalent dynamic-credential engines for other clouds.
- [`../../auth/azure/README.md`](../../auth/azure/README.md) — Azure AD as a way to log *in* to Vault.
- [`../database/README.md`](../database/README.md) — dynamic database credentials with the same lease model.
- [`../../vault-core/README.md`](../../vault-core/README.md) — policies, tokens and leases.
- [`../../integrations/terraform/README.md`](../../integrations/terraform/README.md) — consuming short-lived credentials from automation.
