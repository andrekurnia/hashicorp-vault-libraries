# auth/gcp — basic walkthrough (IAM role setup on a dev server)

The operator steps run against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.

The login step is different: a GCP login only succeeds when Vault can reach Google APIs and the
caller proves a Google Cloud identity (a service-account-signed JWT for `iam` roles, or an
instance identity token for `gce` roles). That step needs a GCP project you control; it cannot
complete against placeholders or from a machine without GCP credentials.

Run every command from this directory (`auth/gcp/examples/basic/`) so the relative paths resolve.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`).
- `jq` optional (used for parsing in a few spots).
- For the login step only: a GCP service account you own and its JSON key file, or a GCE
  instance / GKE node running as that service account; network access from Vault to Google APIs.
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
vault policy write gcp-login ../../policies/gcp-login.hcl
vault policy write gcp-admin ../../policies/gcp-admin.hcl
vault policy list
vault policy read gcp-login
```

## Step 3 — enable the auth method and set mount TTLs

```bash
vault auth enable gcp
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h gcp/
vault auth list -detailed
vault read sys/auth/gcp/tune            # default_lease_ttl 1h, max_lease_ttl 4h
```

## Step 4 — configure Vault's GCP credentials (skip on GCE/GKE with ADC)

Only when Vault does **not** run on Google Cloud with Application Default Credentials does it need
a credentials file to call Google APIs (for example to fetch service-account public keys during
IAM logins). The path below is a placeholder for a service-account key JSON you own; never commit
that file.

```bash
# Optional locally; required on non-GCP servers. Skip when Vault runs with ADC on GCE/GKE.
vault write auth/gcp/config credentials=@<GCP_CREDS_FILE>
```

The read endpoint never returns the private key:

```bash
vault read -format=json auth/gcp/config | grep -E '"(iam_alias|gce_alias)"'
```

## Step 5 — create an IAM role bound to one service account, with explicit TTLs

```bash
vault write auth/gcp/role/dev-role \
  type=iam \
  bound_service_accounts="<GCP_SA_EMAIL>" \
  token_policies="gcp-login" \
  token_ttl=1h \
  token_max_ttl=4h \
  max_jwt_exp=15m

vault read auth/gcp/role/dev-role
vault list auth/gcp/roles              # keys: [dev-role]
```

`<GCP_SA_EMAIL>` is the full address of the service account allowed to log in, for example
`<name>@<project>.iam.gserviceaccount.com`. The same role as HTTP API payloads:
[`../../config/role-dev.json`](../../config/role-dev.json) (IAM) and
[`../../config/role-gce.json`](../../config/role-gce.json) (GCE).

A GCE-type role binds instances instead (optional, requires bound labels/projects to exist):

```bash
vault write auth/gcp/role/dev-gce-role \
  type=gce \
  bound_projects="<GCP_PROJECT_ID>" \
  bound_zones="<GCP_ZONE>" \
  bound_labels="env:dev" \
  bound_service_accounts="<GCP_SA_EMAIL>" \
  token_policies="gcp-login" \
  token_ttl=1h \
  token_max_ttl=4h
```

## Step 6 — log in with the bound service account (requires GCP)

Outside Google Cloud, the CLI helper signs a JWT locally through the IAM Credentials API using
the credentials file, then posts it to `auth/gcp/login`. The requested `jwt_exp` must not exceed
the role's `max_jwt_exp` (15 minutes here).

```bash
# Unset VAULT_TOKEN first: the env var takes precedence over the token stored by `vault login`.
unset VAULT_TOKEN

vault login -method=gcp \
  role="dev-role" \
  service_account="<GCP_SA_EMAIL>" \
  jwt_exp="15m" \
  credentials=@<GCP_CREDS_FILE>

vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"'
# policies includes "default" and "gcp-login"; ttl is about 1h
```

Inside Google Cloud (a GCE instance or GKE node running as the service account), omit the
credentials and JWT parameters and let the helper use the instance identity:

```bash
vault login -method=gcp role="dev-role"
```

Raw API equivalent once you already hold a signed JWT for an `iam` role (or an instance identity
token for a `gce` role):

```bash
vault write -field=token auth/gcp/login role="dev-role" jwt="<SIGNED_JWT>"
```

For more helper options run `vault auth help gcp`.

## Step 7 — verify

Return to the operator token and run the read-only checks in
[`../../verify.sh`](../../verify.sh):

```bash
export VAULT_TOKEN="$ROOT_TOKEN"
bash ../../verify.sh
```

## Step 8 — rotate / revoke / tear down

All rotation, revocation and teardown commands (rotate Vault's service-account key, move the role
to a new service account, revoke tokens, delete roles and config, disable the mount, delete
policies) are in [`../../rotate-revoke.md`](../../rotate-revoke.md). On the dev server, stopping
the process with `Ctrl+C` discards everything because storage is in memory.

## What just happened (why it is designed this way)

- **The GCP identity is the credential.** For `iam` roles the workload's service account signs a
  short JWT (through `projects.serviceAccounts.signJwt` or a self-signed JWT); Vault verifies the
  signature and checks the service account against `bound_service_accounts`. No static Vault
  secret lives on the workload.
- **`iam` vs `gce`:** an `iam` role works anywhere the service account can sign a JWT (on-prem,
  CI, another cloud). A `gce` role only accepts an instance identity token from a GCE instance and
  can additionally constrain project, zone/region, instance group and labels.
- **`max_jwt_exp` caps the login proof.** The role rejects JWTs that claim a longer lifetime than
  `max_jwt_exp` (default 15m), keeping the signed assertion short-lived.
- **`bound_service_accounts` is the access control.** Bind exact service-account emails; the
  wildcard `*` would accept any service account that can sign a JWT.
- **Short TTLs:** role `token_ttl=1h`, `token_max_ttl=4h`, mount ceiling 1h/4h.
- **Least privilege:** the issued token carries only `default` + `gcp-login`; workload read
  policies are attached separately, for example `token_policies="gcp-login,app-read-config"`.
