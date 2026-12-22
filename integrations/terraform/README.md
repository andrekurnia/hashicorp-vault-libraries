# Terraform Vault provider — manage Vault configuration as code and read secrets at apply time

Edition: Vault OSS (all examples are OSS-only)
Minimum versions: Terraform 1.5+, `hashicorp/vault` provider `~> 4.0` (resolved to the latest 4.x), Vault 1.15+; the write-only secret input `data_json_wo` needs provider 5.x and Terraform 1.11+, and the `ephemeral "vault_kv_secret_v2"` resource needs provider 5.x and Terraform 1.10+

The official `hashicorp/vault` Terraform provider lets you declare Vault objects — mounts,
policies, auth roles, secrets — as Terraform resources, and read Vault data into your
Terraform configuration at plan/apply time. This folder is a small, complete module that
manages the Vault side of one application: a dedicated KV v2 mount with explicit lease
TTLs, a read-only workload policy, an AppRole role bound to it, and the application's
config secret. It also shows the part people get wrong: **Terraform state contains the
secret values**, so state has to be stored and handled like a secret.

## What it is

| File | Purpose |
| --- | --- |
| [`policies/terraform-app.hcl`](policies/terraform-app.hcl) | Policy for the **runner** identity that executes Terraform: only the API paths the provider calls for this module. |
| [`policies/app-read-config.hcl`](policies/app-read-config.hcl) | Policy for the **workload** (written to Vault by `vault_policy`): read one KV v2 secret and its metadata. |
| [`config/versions.tf`](config/versions.tf) | Terraform and provider version constraints; a commented remote backend block. |
| [`config/variables.tf`](config/variables.tf) | `vault_addr`, optional `app_role_id`, sensitive `app_db_password`. No token variable. |
| [`config/main.tf`](config/main.tf) | Provider block, `data.vault_auth_backend`, `vault_mount`, `vault_policy`, `vault_approle_auth_backend_role`, `vault_kv_secret_v2`, `data.vault_kv_secret_v2`. |
| [`config/outputs.tf`](config/outputs.tf) | Non-sensitive outputs plus one deliberately masked sensitive output. |
| [`config/.gitignore`](config/.gitignore) | Keeps state, plan files, downloaded providers and variable files out of version control. |
| [`examples/basic/README.md`](examples/basic/README.md) | Runnable walkthrough against an in-memory dev server. |
| [`verify.sh`](verify.sh) | Read-only checks; never prints secret values. |
| [`rotate-revoke.md`](rotate-revoke.md) | Rotation and revocation runbook. |

Objects managed by the module:

| Terraform object | Vault object | Key arguments |
| --- | --- | --- |
| `vault_mount.kv_app` | KV v2 mount at `kv-app/` | `type = "kv"`, `options = { version = "2" }`, `default_lease_ttl_seconds = 3600`, `max_lease_ttl_seconds = 86400`. |
| `vault_policy.app_read_config` | Policy `app-read-config` | `policy = file("${path.module}/../policies/app-read-config.hcl")`. |
| `vault_approle_auth_backend_role.app` | AppRole role `app` on mount `approle` | `role_id` (optional), `token_policies`, `token_ttl = 1200`, `token_max_ttl = 3600`, `token_num_uses = 0`, `secret_id_ttl = 86400`, `secret_id_num_uses = 0`, `bind_secret_id = true`. |
| `vault_kv_secret_v2.app_config` | Secret `kv-app/app/config` in the KV v2 mount | `mount`, `name`, `data_json = jsonencode({ username, password = var.app_db_password, endpoint })`. |
| `data.vault_auth_backend.approle` | Read-only lookup of the existing `approle` mount | `path = "approle"`. |
| `data.vault_kv_secret_v2.app_config` | Read-only lookup of the secret at plan/apply time | `mount`, `name`; result is sensitive. |

## When to use it / When NOT to use it

Use the Terraform Vault provider when:

- Vault objects (mounts, policies, AppRole roles, auth backends, secrets) should be
  reviewed, diffed and applied from version control together with the rest of your
  infrastructure,
- a pipeline needs to read a Vault secret at deploy time (for example to hand it to
  a resource that cannot use Vault directly) with an auditable runner identity,
- you want drift to be visible: the next `terraform plan` shows anything changed outside
  Terraform,
- bootstrap of a self-managed Vault is part of the same workflow
  (`vault_mount`, `vault_policy`, `vault_approle_auth_backend_role`).

Do not use it when:

- applications need secrets at runtime. Terraform is a deployment-time tool; it does not
  re-read Vault when a secret rotates, and it puts values in state. Use Vault Agent
  ([`../vault-agent/README.md`](../vault-agent/README.md)), the injector
  ([`../agent-injector/README.md`](../agent-injector/README.md)), the operator
  ([`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md)) or the
  CSI provider ([`../csi-provider/README.md`](../csi-provider/README.md)) for runtime
  delivery,
- the secret must never be persisted anywhere outside Vault, and you cannot adopt a
  write-only or ephemeral mechanism (see "State and secret material" below),
- you need to manage short-lived credentials (AppRole secret_ids, tokens, leases). Those
  are runtime artefacts, not configuration; issue them with the CLI or an auth method in
  the workload's deployment pipeline,
- a value rotates frequently or is edited by another system. Out-of-band edits are drift
  and Terraform will overwrite them on the next apply.

## How it works

### Provider configuration and authentication

```hcl
provider "vault" {
  address = var.vault_addr
}
```

- `address` is passed as a variable; when omitted the provider also honours `VAULT_ADDR`.
- **No token argument.** The provider reads `VAULT_TOKEN` from the environment (or a token
  helper such as `~/.vault-token` written by `vault login`). Keeping the token out of
  configuration means it cannot leak through `.tfvars`, plan files or state.
- `VAULT_TOKEN` takes precedence over a helper token, so make sure the exported variable is
  the identity you intend to use — in CI, export the runner token only for the Terraform
  step.

### API paths behind each object

The runner policy [`policies/terraform-app.hcl`](policies/terraform-app.hcl) mirrors the
requests the provider makes (checked against the provider source):

| Terraform object | Vault API path(s) | Capabilities needed by the runner |
| --- | --- | --- |
| `data.vault_auth_backend.approle` | `sys/auth/approle` | `read` |
| `vault_mount.kv_app` | `sys/mounts/kv-app`, `sys/mounts/kv-app/tune` | `create`, `read`, `update`, `delete` on the mount; `read`, `update` on the tune path |
| `vault_policy.app_read_config` | `sys/policies/acl/app-read-config` | `create`, `read`, `update`, `delete` |
| `vault_approle_auth_backend_role.app` | `auth/approle/role/app`, `auth/approle/role/app/role-id` | `create`, `read`, `update`, `delete` on the role; `read`, `update` on the role-id |
| `vault_kv_secret_v2.app_config` | `kv-app/data/app/config` | `create`, `read`, `update`, `delete` |
| `data.vault_kv_secret_v2.app_config` | `kv-app/data/app/config` | `read` (same path) |

Notes on the resources:

- **`vault_mount`** creates the mount with `POST sys/mounts/<path>`; lease TTL arguments
  are written through the tune path. `options = { version = "2" }` selects KV v2 (the
  provider also accepts `type = "kv-v2"` as an alias). Every mount example sets both
  `default_lease_ttl_seconds` and `max_lease_ttl_seconds`.
- **`vault_policy`** uploads the HCL text from `policies/app-read-config.hcl`. The file is
  relative to the module (`${path.module}/../policies/...`), so the module directory can be
  moved or called from another working directory.
- **`vault_approle_auth_backend_role`** configures an AppRole role. `role_id` is Optional
  and Computed: leave it unset and Vault generates one (stored in state); set
  `var.app_role_id` to pin a value, which the provider writes with
  `POST auth/approle/role/app/role-id`. `secret_id` values are never created by Terraform.
- **`vault_kv_secret_v2`** writes the secret with `data_json`, a JSON **string** (use
  `jsonencode`). Without `custom_metadata`, the provider touches only the data path.
- **`data.vault_kv_secret_v2`** reads the current version (or `version = N` when given) at
  every plan and apply. Its `data` and `data_json` attributes are marked sensitive by the
  provider.

### Plan, apply and drift

1. `terraform plan` refreshes every object in state, reads the data sources and shows the
   difference between Vault and the configuration.
2. `terraform apply` performs the changes. On the first apply the data source is deferred
   until the secret exists, because its arguments come from resources being created.
3. Anything changed in Vault outside Terraform (a `vault kv put`, a role rewrite, a policy
   edit) shows up as drift on the next plan and is overwritten by the configuration.
4. `terraform destroy` deletes what is in state: the secret is soft-deleted, **the `kv-app/`
   mount is unmounted** (all data on it is destroyed), and the policy and role are deleted.
   The `approle` auth mount is only read through a data source and is left alone.

### State and secret material

This is the most important operational property of managing secrets with Terraform:

- `vault_kv_secret_v2` stores `data_json` in state, and `data.vault_kv_secret_v2` stores
  the value it read. Terraform state for this module therefore contains the secret in
  cleartext, even though CLI output is masked.
- Plan files (`*.tfplan`) and crash logs can contain the same values. `config/.gitignore`
  excludes `*.tfstate`, `*.tfstate.*`, `*.tfplan`, `*.tfvars`, `.terraform/` and crash
  logs; never commit them and never upload plan artefacts to a shared CI location.
- For anything shared, use a **remote backend with encryption at rest, access control and
  state locking** (for example an S3 or GCS bucket with versioning and server-side
  encryption, or a Terraform Cloud workspace). The commented `backend "s3"` block in
  [`config/versions.tf`](config/versions.tf) is a starting point; keep backend credentials
  in the environment, not in the repository. Terraform 1.7+ can additionally encrypt state
  client-side for supported backends — confirm support for your backend and version before
  relying on it.
- Treat state access as secret access: anyone who can read the state or its versions can
  read the secret. Restrict bucket IAM and state version history accordingly.
- Outputs do not change this. `app_config_password` is marked `sensitive`, so the CLI
  prints a redaction marker instead of the value, but the value is still in state.

Ways to keep secret values out of state (all version-sensitive — confirm before adopting):

| Mechanism | Requires | Effect |
| --- | --- | --- |
| `data_json_wo` + `data_json_wo_version` on `vault_kv_secret_v2` | Provider 5.x and Terraform 1.11+ (write-only arguments). Not available in provider 4.x. | The secret is sent to Vault but not stored in state; bump `data_json_wo_version` to push a new value. Conflicts with `data_json`. |
| `ephemeral "vault_kv_secret_v2"` resource | Provider 5.x and Terraform 1.10+ (ephemeral resources). | Reads a KV v2 secret without writing it to state; the value may only be used in ephemeral contexts (for example other write-only arguments or ephemeral outputs). |

The module in `config/` deliberately stays on provider `~> 4.0` with `data_json` so the
walkthrough runs on Terraform 1.5+; the README of the provider marks the
`vault_kv_secret_v2` data source as deprecated in newer releases in favour of the ephemeral
resource.

### Runner identity and least privilege

- Run Terraform with a dedicated identity carrying only
  [`policies/terraform-app.hcl`](policies/terraform-app.hcl): one mount, one policy, one
  role and one KV path. The policy has no wildcard, no `sudo`, no `/sys` beyond those
  paths, and cannot read or write other secrets.
- The runner policy is applied by a more privileged bootstrap identity (in the lab, the
  dev root token) and is not managed by this module — a runner should not be able to widen
  its own rights.
- The workload identity is separate: the AppRole role `app` carries `app-read-config`
  (read `kv-app/data/app/config`, read `kv-app/metadata/app/config`, list
  `kv-app/metadata/app`). Workloads log in with `role_id` + `secret_id`; secret_ids are
  issued outside Terraform and bounded by `secret_id_ttl = 86400` and
  `secret_id_num_uses = 0`.
- Token TTLs are explicit: `token_ttl = 1200` (20 minutes), `token_max_ttl = 3600` (1 hour),
  `token_num_uses = 0` (renewable until the max TTL).

## Prerequisites

- Terraform 1.5+ and the `hashicorp/vault` provider `~> 4.0` (downloaded by `terraform init`).
- Vault 1.15+ reachable at `var.vault_addr`; for the walkthrough an in-memory dev server on
  `127.0.0.1:8200`.
- An identity for the runner: `VAULT_TOKEN` exported in the environment, carrying
  `terraform-app` (the lab uses the dev root token because it has to write that policy first).
- The `approle` auth method enabled on the target Vault (`vault auth enable approle`), or
  switch `config/main.tf` to the commented `vault_auth_backend` resource and grant the
  runner `sys/auth/approle` create/delete.
- `vault` CLI 1.15+ for the setup and verification commands, `bash` for `verify.sh`, and
  `jq` for the optional rotation commands.
- Network access to `registry.terraform.io` for `terraform init`.

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). In short:

1. Terminal 1: `vault server -dev -dev-listen-address="127.0.0.1:8200"` (in-memory, local
   development only).
2. Terminal 2: `export VAULT_ADDR="http://127.0.0.1:8200"`,
   `export VAULT_TOKEN="<ROOT_TOKEN>"`, `vault auth enable approle`,
   `vault policy write terraform-app ../../policies/terraform-app.hcl`.
3. `terraform -chdir=../../config init` and `terraform -chdir=../../config validate`.
4. `terraform -chdir=../../config plan -var="vault_addr=$VAULT_ADDR"` shows four resources
   to create; `terraform -chdir=../../config apply -var="vault_addr=$VAULT_ADDR"` creates
   them and prints the outputs.
5. `terraform -chdir=../../config output` shows the visible outputs and masks
   `app_config_password`; `terraform -chdir=../../config output app_config_keys` lists the
   key names only.
6. `vault secrets list`, `vault read sys/mounts/kv-app/tune`,
   `vault policy read app-read-config`, `vault read auth/approle/role/app`,
   `vault kv metadata get kv-app/app/config` confirm the objects without printing values.
7. `bash ../../verify.sh`, then [`rotate-revoke.md`](rotate-revoke.md).
8. `terraform -chdir=../../config destroy -var="vault_addr=$VAULT_ADDR"` removes the
   Terraform-managed objects.

## Verification

[`verify.sh`](verify.sh) is read-only and prints no secret values:

- Vault: status fields; both policies present; the paths and capabilities of
  `terraform-app` and `app-read-config`; the `kv-app/` mount tuning (`default_lease_ttl`,
  `max_lease_ttl`); KV metadata for `kv-app/app/config`; the `approle/` mount and the `app`
  role's bindings and TTLs.
- Optional capability probe: when `APP_TOKEN` holds a token issued for `app-read-config`,
  it prints the token's capabilities on `kv-app/data/app/config`,
  `kv-app/metadata/app/config`, `kv-app/metadata/app` and
  `sys/policies/acl/app-read-config` (expected `read`, `read`, `list`, `deny`).
- Terraform: the three non-sensitive outputs (`kv_mount_path`, `app_role_name`,
  `app_config_keys`) read with `terraform output -json`. It never reads
  `terraform.tfstate` and never prints a sensitive output.

```bash
export VAULT_ADDR="<VAULT_ADDR>"
export VAULT_TOKEN="<OPERATOR_TOKEN>"
bash verify.sh
```

## Rotation and revocation

[`rotate-revoke.md`](rotate-revoke.md) is the runbook. Summary:

| Object | Rotate | Revoke / remove |
| --- | --- | --- |
| KV config secret (`vault_kv_secret_v2`) | Change `TF_VAR_app_db_password` and run `terraform apply` (new KV version); destroy old versions with `vault kv destroy -versions=<VERSION> kv-app/app/config`. | `vault kv metadata delete kv-app/app/config`, or `terraform destroy` (unmounts `kv-app/`). |
| AppRole secret_ids | `vault write -f -field=secret_id auth/approle/role/app/secret-id > <file>`; default TTL 24h. | `vault list -format=json auth/approle/role/app/secret-id`, then `vault write auth/approle/role/app/secret-id-accessor/destroy secret_id_accessor="<SECRET_ID_ACCESSOR>"`. |
| AppRole role_id | Set `TF_VAR_app_role_id="<NEW_ROLE_ID>"` and `terraform apply`, or leave unset and let Vault generate one. | Delete the role (`vault delete auth/approle/role/app`) or let `terraform destroy` remove it. |
| Tokens issued through `approle` | Re-login; tokens live at most `token_max_ttl` (1h). | `vault token revoke -accessor "<ACCESSOR>"` or `vault token revoke -prefix auth/approle/login`. |
| Workload policy | Edit `policies/app-read-config.hcl` and `terraform apply`. | `terraform destroy`, or `vault policy delete app-read-config`. |
| Runner token / policy | Issue a new scoped token; rewrite `terraform-app` from a privileged identity. | `vault token revoke -accessor "<OLD_ACCESSOR>"`; real clusters: [`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md). |
| Local state | Not rotatable: delete it after `destroy`, or destroy the remote state object. | `rm -f config/terraform.tfstate* config/*.tfplan; rm -rf config/.terraform`. |

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Error: No value for required variable` for `vault_addr` | Variable not passed and no `TF_VAR_vault_addr` set | Pass `-var="vault_addr=$VAULT_ADDR"` or `export TF_VAR_vault_addr="<VAULT_ADDR>"`. |
| `Error: error reading from Vault` / `connection refused` during `init` or `plan` | `vault_addr` wrong, dev server not running, or port 8200 used | Check `vault status` with the same `VAULT_ADDR`; start the dev server on a free port. |
| `403` / `permission denied` on `sys/mounts/kv-app` | Runner token lacks `terraform-app` capabilities | Apply [`policies/terraform-app.hcl`](policies/terraform-app.hcl) to the runner identity (or re-export the right `VAULT_TOKEN`). |
| `permission denied` on `sys/auth/approle` | Runner policy has no `read` on `sys/auth/approle`, or `approle` is not enabled | Enable the auth method (`vault auth enable approle`) and keep the `sys/auth/approle` read block in the runner policy. |
| `data.vault_auth_backend.approle: no mount found` | `approle` auth method not enabled on the target Vault | `vault auth enable approle`, or use the commented `vault_auth_backend` resource in `config/main.tf`. |
| `path is already in use at kv-app/` | A mount already exists at `kv-app/` but is not in state (state was lost, or it was created by hand) | Import it with `terraform import vault_mount.kv_app kv-app` or choose another path. |
| `data.vault_kv_secret_v2.app_config: no secret found` | The data source was read before the secret existed, or mount/name are wrong | Keep its arguments referencing `vault_kv_secret_v2.app_config` and `vault_mount.kv_app` so the read is deferred to apply; confirm `vault kv metadata get kv-app/app/config`. |
| `Error acquiring the state lock` | An interrupted run left a lock in the backend | Confirm no other run is active, then `terraform force-unlock <LOCK_ID>`. |
| `nonsensitive` error: "the given value is not sensitive" | A provider version that does not mark the data source result as sensitive (or an output refactor) | Remove the `nonsensitive()` wrapper in `config/outputs.tf` and mark that output `sensitive = true` instead. |
| `Unsupported argument: data_json_wo` (or `ephemeral` block rejected) | Provider is 4.x and/or Terraform is older than 1.10/1.11 | `data_json_wo` needs provider 5.x and Terraform 1.11+; `ephemeral` needs provider 5.x and Terraform 1.10+; upgrade deliberately or keep `data_json`. |
| `terraform plan` wants to change a value you edited in Vault | Out-of-band change is drift; the configuration wins on apply | Make the change through the variable or policy file and apply, or stop managing that object with Terraform. |
| State file contains the secret in plain text | Expected with `data_json` and the `vault_kv_secret_v2` data source | Move state to an encrypted remote backend, restrict access, never commit `*.tfstate*`, and consider `data_json_wo` or the ephemeral resource. |

## Security notes

- **State is secret material.** `vault_kv_secret_v2` and `data.vault_kv_secret_v2` write the
  secret to state and plan files. Use a remote backend with encryption at rest, access
  control and versioning; encrypt state client-side too if your Terraform version and
  backend support it. `config/.gitignore` covers local files, but a remote backend is the
  real control.
- **No tokens in code or variables.** `provider "vault"` sets only `address`; the token
  comes from `VAULT_TOKEN`. Never add `token = "..."` to the provider block, a `.tfvars`
  file or a CI variable that is echoed in logs.
- **Least-privilege runner.** `terraform-app` grants only the paths in the table above.
  Review changes to it from a privileged identity; never give the runner `sudo` or
  wildcards, and avoid running pipelines with a root token.
- **Separate runner and workload identities.** The runner manages configuration; the
  workload reads one KV secret through `app-read-config`. Do not attach the runner policy
  to a workload or the workload policy to the runner.
- **No runtime credentials in Terraform.** AppRole secret_ids, tokens and leases are
  issued by the pipeline or the workload with explicit TTLs (`secret_id_ttl = 86400`,
  `secret_id_num_uses = 0`, `token_ttl = 1200`, `token_max_ttl = 3600`), never stored as
  Terraform resources or outputs.
- **Sensitive variables and outputs.** `app_db_password` is a `sensitive` variable (supply
  it via `TF_VAR_app_db_password` from a secret manager); `app_config_password` is a
  `sensitive` output. Neither protects the state file — masking is a display feature, not
  encryption.
- **Know what `destroy` removes.** `terraform destroy` unmounts `kv-app/` and deletes all
  versions of the secret on it. Protect long-lived mounts with `lifecycle {
  prevent_destroy = true }` or remove them from state with `terraform state rm`.
- **Pin the provider.** `config/.terraform.lock.hcl` pins the provider version and
  checksums; review provider release notes (especially the 4.x to 5.x step that introduces
  write-only and ephemeral handling) before upgrading.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Checks: [`verify.sh`](verify.sh)
- Rotation and revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling integrations: [`../vault-agent/README.md`](../vault-agent/README.md),
  [`../agent-injector/README.md`](../agent-injector/README.md),
  [`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md),
  [`../csi-provider/README.md`](../csi-provider/README.md)
- Auth and secrets: [`../../auth/approle/README.md`](../../auth/approle/README.md),
  [`../../secrets/kv/README.md`](../../secrets/kv/README.md)
- Operations: [`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md)
- Use cases: [`../../use-cases/mid/M1.5-terraform-provider-secrets-at-apply.md`](../../use-cases/mid/M1.5-terraform-provider-secrets-at-apply.md)
