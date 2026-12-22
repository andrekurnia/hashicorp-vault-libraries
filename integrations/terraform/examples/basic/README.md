# Terraform Vault provider basics — configure Vault and read secrets at apply time

This walkthrough runs a dev-mode Vault server on your workstation and drives it with the
official `hashicorp/vault` Terraform provider (pinned to `~> 4.0`). Terraform creates a
dedicated KV v2 mount, a read-only workload policy, an AppRole role and a KV secret, then
reads that secret back through a data source into a sensitive output. The Vault server is
`vault server -dev`: an **in-memory dev server for local development only** — unsealed,
with a fixed root token, and it loses everything when you stop it. Read
[`../../README.md`](../../README.md) before adapting any of this to a real Vault.

You will:

1. start an in-memory dev Vault server and enable the `approle` auth method,
2. write the Terraform runner policy and export CLI settings,
3. run `terraform init`, `validate`, `plan` and `apply` against the configuration in `config/`,
4. inspect the non-sensitive outputs and how Terraform masks the sensitive one,
5. confirm the created objects in Vault without printing secret values,
6. run `verify.sh` and then the rotation/revocation runbook.

## Prerequisites

- Terraform 1.5 or later on your PATH (`terraform version`)
- Vault CLI 1.15 or later (`vault version`)
- Local port `8200` free for the dev server
- Network access to `registry.terraform.io` so `terraform init` can download
  `hashicorp/vault` (provider 4.x)
- `bash` for `verify.sh`; `jq` is optional and only used in the rotation runbook
- Run every command from `integrations/terraform/examples/basic` (the Terraform
  configuration lives two levels up, in `config/`, and is addressed with `-chdir`)

## Step 1 — start the dev server (Terminal 1)

```bash
# IN-MEMORY, LOCAL DEVELOPMENT ONLY. Keep this terminal open; Ctrl+C discards everything.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

The server prints its root token once at startup. Copy it into the `<ROOT_TOKEN>`
placeholder in Step 2 — do not paste it into a file in this repository.

## Step 2 — export CLI settings and prepare the `approle` mount (Terminal 2)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"

vault status

# The approle auth method is platform bootstrap, not part of the Terraform stack:
# config/main.tf reads it through data.vault_auth_backend instead of creating it.
vault auth enable approle

# The policy the Terraform runner identity needs. The walkthrough uses the dev root token
# as the runner because it has to write this policy first; on a real server the runner is
# a scoped token (or AppRole) carrying exactly this policy:
#   vault policy write terraform-app ../../policies/terraform-app.hcl
#   vault token create -policy=terraform-app -ttl=30m -renewable=false -field=token
vault policy write terraform-app ../../policies/terraform-app.hcl
```

[`../../policies/terraform-app.hcl`](../../policies/terraform-app.hcl) lists the exact API
paths the provider calls for this configuration: the `kv-app` mount and its tune settings,
one policy (`app-read-config`), one AppRole role and its role-id, the `sys/auth/approle`
read for the data source, and one KV v2 data path.

## Step 3 — initialise and validate the configuration

```bash
terraform -chdir=../../config init
terraform -chdir=../../config validate
```

`init` downloads `hashicorp/vault` 4.x and writes the provider lock file
`config/.terraform.lock.hcl` (commit that file; `config/.gitignore` already excludes
`.terraform/` and state files). `validate` checks syntax and types without contacting
Vault beyond the provider schema.

## Step 4 — plan and apply

```bash
terraform -chdir=../../config plan -var="vault_addr=$VAULT_ADDR"
```

The plan lists four resources to create:
`vault_mount.kv_app`, `vault_policy.app_read_config`,
`vault_approle_auth_backend_role.app` and `vault_kv_secret_v2.app_config`. The
`vault_kv_secret_v2` data source is not read during the first plan: its arguments point at
resources that do not exist yet, so Terraform defers the read to apply.

```bash
terraform -chdir=../../config apply -var="vault_addr=$VAULT_ADDR"
```

Review the plan and type `yes` at the prompt. Apply creates the objects in order (mount,
policy, role, secret), then reads the secret back through the data source and prints the
outputs. `vault_addr` is passed as a variable; `VAULT_TOKEN` is read by the provider from
the environment and never appears in a file.

## Step 5 — read the outputs (values stay masked where they should)

```bash
terraform -chdir=../../config output
terraform -chdir=../../config output kv_mount_path
terraform -chdir=../../config output app_config_keys
```

Expected: `kv_mount_path` is `kv-app`, `app_role_name` is `app`, `app_config_keys` lists
`endpoint`, `password` and `username` (the `keys()` result is unwrapped with
`nonsensitive()` on purpose — names only), and `app_config_password` shows a redaction
marker such as `(sensitive value)` instead of the password. The value still exists in
`config/terraform.tfstate`, which is why that file is ignored and must never be shared.
Only run `terraform output -raw app_config_password` in a controlled script that pipes
the value into another secret store.

## Step 6 — confirm the Vault objects without printing values

```bash
vault secrets list
vault read sys/mounts/kv-app/tune
vault policy read app-read-config
vault read auth/approle/role/app
vault kv metadata get kv-app/app/config
```

Expected: `kv-app/` is a KV mount; the tune settings show `default_lease_ttl` 3600 and
`max_lease_ttl` 86400; `app-read-config` has three read/list paths on `kv-app/...` and
nothing else; the AppRole role shows `token_ttl` 1200, `token_max_ttl` 3600,
`token_num_uses` 0, `secret_id_ttl` 86400, `secret_id_num_uses` 0; the metadata shows
version 1 of `app/config` with its timestamps — no secret values are printed by any of
these commands.

## Step 7 — verify

```bash
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only and prints no secret values. It checks
both policies' paths and capabilities, the `kv-app` mount tuning, the `app/config` KV
metadata, the `approle` mount and the `app` role's TTLs, and the three non-sensitive
Terraform outputs. It never reads `terraform.tfstate`. If you export an `APP_TOKEN` issued
for the `app-read-config` policy, it also probes that token's capabilities on the managed
paths (expected: `read`, `read`, `list`, `deny`); without it that section is skipped.

## Step 8 — rotate, revoke and tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md): rotating the KV value through
the `app_db_password` variable and destroying old versions, issuing and destroying AppRole
secret_ids, rotating the role_id, revoking tokens by accessor, rewriting the policy, and
cleaning up state files.

When you are done with the lab, destroy what Terraform created and stop the server:

```bash
terraform -chdir=../../config destroy -var="vault_addr=$VAULT_ADDR"
unset VAULT_TOKEN VAULT_ADDR
```

`destroy` unmounts `kv-app/`, which deletes every version of the secret on it, and removes
the policy and the role. The `approle` auth mount stays because Terraform only read it.
In Terminal 1 press Ctrl+C to stop the in-memory server; then delete the local state file
as described in section 7 of the runbook.

## What just happened (why it is designed this way)

- **Configuration as code, one owner per object.** The mount, the workload policy, the
  AppRole role and the secret are all in state, so a reviewer sees the complete desired
  state in `config/main.tf` and the policy text in `policies/*.hcl`.
- **Bootstrap is not in the stack.** The `approle` auth method is enabled once outside
  Terraform and read through `data.vault_auth_backend`. Enabling and disabling auth
  methods from a pipeline is a wider permission than day-to-day changes need; the
  commented `vault_auth_backend` resource in `config/main.tf` shows the alternative.
- **The runner and the workload are different identities.** The runner carries
  `terraform-app` (manage four objects); the workload carries `app-read-config` (read one
  KV path). The runner's policy cannot read the secret it writes beyond the single data
  path it manages, and it cannot touch other mounts, policies or roles.
- **Explicit TTLs.** KV mount 1h default / 24h max; role token `20m`/`1h`, secret_id
  `24h`; `token_num_uses` and `secret_id_num_uses` are 0 and documented (renewable until
  max TTL; one secret_id can log in until it expires).
- **No token in code.** `provider "vault"` sets only `address`; the token comes from
  `VAULT_TOKEN`. `config/variables.tf` has no token variable, so it cannot leak into
  `terraform.tfvars` or a plan file.
- **Reading at apply time is deliberate and costly.** `data.vault_kv_secret_v2` is
  refreshed on every plan and apply, so the secret lands in state. That is acceptable when
  the state backend is remote and encrypted, and it is why `data_json_wo` (provider 5.x,
  Terraform 1.11+) or the ephemeral resource are documented in the README as the way to
  keep secret values out of state.
- **Sensitive outputs are the only exit.** `app_config_password` is marked `sensitive`
  and masked in CLI output; `app_config_keys` uses `nonsensitive(keys(...))` to reveal
  only key names. Nothing else in the module prints a value.
