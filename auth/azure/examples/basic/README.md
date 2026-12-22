# auth/azure — basic walkthrough (managed identity role setup on a dev server)

The operator steps (Steps 1–5 and 7–8) run against a throwaway **in-memory dev server**
(`vault server -dev`). It is **local development only**: storage lives in RAM and disappears when
the process exits, so never treat it as a production pattern.

The login step (Step 6) is different: an Azure login only succeeds when the caller presents a
Microsoft Entra ID (Azure AD) managed-identity JWT that Vault can validate against the tenant and
the role's `bound_service_principal_ids`, and when Vault itself holds a client ID/secret with
permission to call Azure APIs. That step needs an Azure subscription you own and must run from an
Azure VM, VM scale set or another workload with a managed identity — it cannot complete against
placeholders from a workstation.

Run every command from this directory (`auth/azure/examples/basic/`) so the relative paths resolve.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`).
- `jq` optional (used for parsing in a few spots).
- For the login step only:
  - an Azure tenant and an app registration (service principal) for **Vault**, with its tenant ID,
    client ID and a client secret value you own;
  - a VM, VM scale set or other Azure compute resource with a managed identity (system-assigned or
    user-assigned) whose service principal object ID you know;
  - outbound access from Vault to Microsoft Entra ID / Azure Resource Manager.
- A free local port `8200`. Clear any existing Vault environment first:
  ```bash
  unset VAULT_ADDR VAULT_TOKEN
  ```

## Step 1 — start the in-memory dev server

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Copy the `Root Token:` value printed by the server and export it **only** in your working shell:

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"      # the dev root token printed by the server
export ROOT_TOKEN="$VAULT_TOKEN"
vault status                           # Sealed: false, Storage: inmem
```

## Step 2 — write the policies

```bash
vault policy write azure-login ../../policies/azure-login.hcl
vault policy write azure-admin ../../policies/azure-admin.hcl
vault policy list
vault policy read azure-login
```

## Step 3 — enable the auth method and set mount TTLs

```bash
vault auth enable azure
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h azure/
vault auth list -detailed
vault read sys/auth/azure/tune            # default_lease_ttl 1h, max_lease_ttl 4h
```

## Step 4 — configure the mount (tenant, Vault's app registration, resource)

All three identity values are placeholders for real values from the tenant you own. Replace them
before any real login attempt; the write itself is accepted locally as long as the fields are
present.

```bash
vault write auth/azure/config \
  tenant_id="<AZURE_TENANT_ID>" \
  client_id="<AZURE_CLIENT_ID>" \
  client_secret="<CLIENT_SECRET>" \
  resource="https://management.azure.com/" \
  environment="AzurePublicCloud"
```

- `tenant_id` — the Entra ID tenant that issues the managed-identity tokens.
- `client_id` / `client_secret` — the app registration **Vault** uses to read VM/VMSS metadata
  from Azure when a role uses additional constraints beyond the service principal ID. The secret is
  never returned by reads (`vault read auth/azure/config` shows only non-secret fields).
- `resource` — the audience the login JWT must be issued for. Keep the Azure Resource Manager
  default `https://management.azure.com/` unless you have a specific reason to change it.
- `environment` — `AzurePublicCloud` (default), `AzureUSGovernmentCloud`, `AzureChinaCloud` or
  `AzureGermanCloud`.

The same payload as JSON: [`../../config/config-payload.json`](../../config/config-payload.json).

Confirm the non-secret fields:

```bash
vault read -format=json auth/azure/config | grep -E '"(tenant_id|resource|environment|client_id)"'
```

## Step 5 — create a role bound to one managed identity, with explicit TTLs

`bound_service_principal_ids` takes the **object ID** of the managed identity's service principal
(not the application/client ID). It is the access control: only tokens issued to those principals
can log in through this role.

```bash
vault write auth/azure/role/dev-role \
  bound_service_principal_ids="<SP_OBJECT_ID>" \
  token_policies="azure-login" \
  token_ttl=1h \
  token_max_ttl=4h

vault read auth/azure/role/dev-role
vault list auth/azure/role             # keys: [dev-role]
```

Note the collection path is singular: `auth/azure/role` for list, `auth/azure/role/<name>` for a
single role. The same role as a JSON payload: [`../../config/role-dev.json`](../../config/role-dev.json).

Optional stricter bindings (each one makes Vault call Azure APIs at login time, so it needs the
matching login parameters and Azure read permissions on the app registration):

```bash
vault write auth/azure/role/dev-role \
  bound_service_principal_ids="<SP_OBJECT_ID>" \
  bound_subscription_ids="<AZURE_SUBSCRIPTION_ID>" \
  bound_resource_groups="<AZURE_RESOURCE_GROUP>" \
  bound_locations="<AZURE_REGION>" \
  token_policies="azure-login" \
  token_ttl=1h \
  token_max_ttl=4h
```

Use `bound_group_ids="<ENTRA_GROUP_OBJECT_ID>"` instead of `bound_service_principal_ids` to bind
group membership; the two fields are mutually exclusive and exactly one of them is required.

## Step 6 — log in from an Azure workload with a managed identity (requires Azure)

This step only works on an Azure compute resource (VM or VM scale set) that has a managed
identity, with Vault reachable from that workload and configured in Step 4 with real values. On a
workstation the helper cannot fetch an instance token and the login fails.

```bash
# Unset VAULT_TOKEN first: the env var takes precedence over the token stored by `vault login`.
unset VAULT_TOKEN

# Run inside the Azure VM / VMSS that has the managed identity bound to the role.
vault login -method=azure role="dev-role"

vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"'
# policies includes "default" and "azure-login"; ttl is about 1h
```

The helper requests a token from the instance metadata service for the default resource
`https://management.azure.com/` and posts it to `auth/azure/login`. For more options run
`vault auth help azure`.

Raw API equivalent with a managed-identity JWT you obtained yourself (for example from the IMDS
endpoint `http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fmanagement.azure.com%2F`
with header `Metadata: true`):

```bash
vault write -field=token auth/azure/login role="dev-role" jwt="<MSI_JWT>"
```

When the role also uses `bound_subscription_ids`, `bound_resource_groups`, `bound_locations` or
`bound_scale_sets`, the login call must carry the matching metadata so Vault can check it against
the Azure API:

```bash
vault write -field=token auth/azure/login \
  role="dev-role" \
  jwt="<MSI_JWT>" \
  subscription_id="<AZURE_SUBSCRIPTION_ID>" \
  resource_group_name="<AZURE_RESOURCE_GROUP>" \
  vm_name="<AZURE_VM_NAME>"
```

(Use `vmss_name="<AZURE_VMSS_NAME>"` instead of `vm_name` for a scale set.)

## Step 7 — verify

Return to the operator token and run the read-only checks in
[`../../verify.sh`](../../verify.sh):

```bash
export VAULT_TOKEN="$ROOT_TOKEN"
bash ../../verify.sh
```

## Step 8 — rotate / revoke / tear down

All rotation, revocation and teardown commands (rotate the client secret in Entra ID and in the
mount config, rotate the stored root credential, rebind the role to a new identity or group,
revoke tokens, delete the role/config, disable the mount, delete policies) are in
[`../../rotate-revoke.md`](../../rotate-revoke.md). On the dev server, stopping the process with
`Ctrl+C` discards everything because storage is in memory.

## What just happened (why it is designed this way)

- **The managed identity is the credential.** The workload asks the Azure instance metadata service
  for a short-lived JWT scoped to `https://management.azure.com/` and exchanges it at
  `auth/azure/login`. No static Vault secret is stored on the VM.
- **Two different identities are involved.** The *workload's* managed identity is proven by the
  JWT and checked against `bound_service_principal_ids` (or `bound_group_ids`). *Vault's own* app
  registration (`client_id`/`client_secret` in `auth/azure/config`) is what Vault uses to validate
  additional bindings such as resource group, subscription, location or scale set against Azure.
- **Only one of service principal IDs or group IDs.** Exactly one of `bound_service_principal_ids`
  and `bound_group_ids` is required; they cannot be combined.
- **Short TTLs:** role `token_ttl=1h`, `token_max_ttl=4h`, mount ceiling 1h/4h.
- **Least privilege:** the issued token carries only `default` + `azure-login`; workload read
  policies are attached separately, for example `token_policies="azure-login,app-read-config"`.
- **User-assigned managed identities are recommended for ephemeral workloads** so the identity
  outlives the compute resource and can be pre-bound in the role.
