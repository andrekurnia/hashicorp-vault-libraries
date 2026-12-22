# Rotating and revoking — Terraform-managed Vault configuration

Commands assume `VAULT_ADDR` points at your Vault server, `VAULT_TOKEN` is an operator or
runner token allowed to manage the objects in [`config/main.tf`](config/main.tf) (the
permissions in [`policies/terraform-app.hcl`](policies/terraform-app.hcl) are enough for
everything Terraform itself does), and you run Terraform from
`integrations/terraform/examples/basic`. Never print a token or a secret value; inspect
metadata, versions and key names only.

```bash
# Every Terraform command in this runbook uses this form:
terraform -chdir=../../config <command> -var="vault_addr=$VAULT_ADDR"
```

Remember the direction of ownership: anything in Terraform state is reset to the
configuration on the next `terraform apply`. Rotate Terraform-managed values by changing
the variable or the policy file and applying again, not by editing Vault out of band —
out-of-band changes show up as drift and are undone on the next apply.

## 1. Rotate the KV v2 config secret

```bash
# Preferred: let Terraform write a new secret version from a sensitive variable.
export TF_VAR_app_db_password="<NEW_DB_PASSWORD>"
terraform -chdir=../../config apply -var="vault_addr=$VAULT_ADDR"

# Version history and metadata only (never values).
vault kv metadata get kv-app/app/config

# Permanently destroy an old version that must not be recoverable.
vault kv destroy -versions=<OLD_VERSION> kv-app/app/config
```

`vault kv put kv-app/app/config ...` also creates a new version, but Terraform still has
the previous `data_json` in state and will overwrite the value again on the next apply
(and on any refresh/plan that detects the difference). Use Terraform for changes you want
to keep.

## 2. Rotate AppRole secret_ids and the role_id

secret_ids are runtime credentials, not configuration, so Terraform does not create them.
Issue and rotate them with the CLI or your deployment pipeline:

```bash
# Issue a new secret_id without printing it: write it straight to a 0600 file.
WORKDIR="${WORKDIR:-$HOME/vault-terraform-lab}"
mkdir -p "$WORKDIR"
umask 077
vault write -f -field=secret_id auth/approle/role/app/secret-id > "$WORKDIR/secret-id.new"
chmod 600 "$WORKDIR/secret-id.new"

# List existing secret_id accessors (identifiers only) and destroy the old ones.
vault list -format=json auth/approle/role/app/secret-id | jq -r '.[]'
vault write auth/approle/role/app/secret-id-accessor/destroy \
  secret_id_accessor="<SECRET_ID_ACCESSOR>"
```

`secret_id_ttl = 86400` and `secret_id_num_uses = 0` are set on the role in
[`config/main.tf`](config/main.tf): a secret_id expires after 24 hours and can log in any
number of times until then, so rotate on a schedule shorter than 24 hours or lower the
TTL.

```bash
# Rotate the role_id: pin a new value through the variable, then apply.
export TF_VAR_app_role_id="<NEW_ROLE_ID>"
terraform -chdir=../../config apply -var="vault_addr=$VAULT_ADDR"
unset TF_VAR_app_role_id
```

The provider writes the role_id with `POST auth/approle/role/app/role-id`. A new role_id
invalidates logins that used the old one; secret_ids stay valid until they expire or are
destroyed.

## 3. Revoke tokens issued through the role

```bash
# List tokens minted by AppRole logins.
vault list -format=json auth/token/accessors | jq -r '.[]' | while read -r acc; do
  vault token lookup -accessor "$acc" -format=json \
    | jq -r 'select(.data.path | startswith("auth/approle/login")) | "\(.data.accessor) \(.data.display_name) ttl=\(.data.ttl)"'
done

vault token revoke -accessor "<ACCESSOR>"
vault token revoke -prefix auth/approle/login
```

To stop new logins first, delete the role (`vault delete auth/approle/role/app`), revoke
the tokens above, then let the next `terraform apply` recreate the role. Any leases those
tokens created end at their TTL; revoke one early with
`vault lease revoke "<LEASE_ID>"`.

## 4. Rotate the workload policy

```bash
# Edit policies/app-read-config.hcl, then let Terraform rewrite the Vault policy.
terraform -chdir=../../config apply -var="vault_addr=$VAULT_ADDR"

# Confirm the stored policy text matches the file (paths and capabilities only).
vault policy read app-read-config | grep -E '^(path|  capabilities)'
```

The runner policy [`policies/terraform-app.hcl`](policies/terraform-app.hcl) is not
managed by this module (the runner cannot be trusted to widen its own rights). Update it
with `vault policy write terraform-app ../../policies/terraform-app.hcl` from a more
privileged identity, then review the diff before the next apply.

## 5. Rotate the runner's own token

In the walkthrough the runner token is the dev server's root token, which disappears when
the dev server stops. On a real cluster, issue a scoped token carrying `terraform-app`
(for example a dedicated AppRole or Kubernetes auth role for the pipeline), revoke the old
one, and follow
[`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md) for
anything root-level.

```bash
vault token revoke -accessor "<OLD_ACCESSOR>"
```

## 6. Destroy the Terraform-managed objects

```bash
terraform -chdir=../../config destroy -var="vault_addr=$VAULT_ADDR"
```

This soft-deletes the secret, **unmounts `kv-app/`** (destroying every version of every
secret on that mount), deletes the `app-read-config` policy and deletes the AppRole role
`app`. The `approle` auth mount itself was only read through a data source, so it stays.
If the mount or role also exists outside this state, do not run `destroy` blindly: remove
the resource from state with `terraform state rm <address>` or add a `lifecycle {
prevent_destroy = true }` block instead.

## 7. Clean up local state and working files

Terraform state holds the secret values from `vault_kv_secret_v2` and the
`vault_kv_secret_v2` data source in cleartext, and plan files can hold the same values.
Delete them when the lab is finished (on a real team, destroy the remote state object
through your backend instead):

```bash
ls -la ../../config
rm -f ../../config/terraform.tfstate ../../config/terraform.tfstate.backup
rm -f ../../config/*.tfplan
rm -rf ../../config/.terraform
rm -rf "$WORKDIR"
```

Keep `config/.terraform.lock.hcl` if you continue working in this directory: it pins the
provider version and checksums.

## 8. Remove Vault-side leftovers (when destroy did not run)

For example after losing state, or when the stack was created by hand during testing:

```bash
vault delete auth/approle/role/app
vault policy delete app-read-config
vault kv metadata delete kv-app/app/config
vault secrets disable kv-app/

# Only in a disposable lab: disable the auth mount too.
vault auth disable approle/

# The runner policy was applied outside Terraform; delete it from a privileged identity.
vault policy delete terraform-app

# Confirm the removals.
vault policy list
vault secrets list
vault auth list
```

## 9. Clear the local shell

```bash
unset VAULT_TOKEN VAULT_ADDR TF_VAR_app_db_password TF_VAR_app_role_id APP_TOKEN WORKDIR
```
