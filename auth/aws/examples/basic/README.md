# auth/aws — basic walkthrough (IAM auth role setup on a dev server)

The operator steps run against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.

The final login step is different: IAM login only succeeds when the caller holds real AWS
credentials for an IAM principal that matches the role's `bound_iam_principal_arn`, and when the
Vault server can reach AWS STS. That step therefore needs an AWS account you control; it cannot
complete against placeholders or from a machine without AWS credentials.

Run every command from this directory (`auth/aws/examples/basic/`) so the relative paths resolve.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`).
- `jq` optional (used for parsing in a few spots).
- For the login step only: AWS credentials for the principal bound to the role (environment
  variables, shared credentials file, EC2 instance profile or ECS task role) and network access
  from Vault to AWS STS.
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
vault policy write aws-login ../../policies/aws-login.hcl
vault policy write aws-admin ../../policies/aws-admin.hcl
vault policy list
vault policy read aws-login
```

## Step 3 — enable the auth method and set mount TTLs

```bash
vault auth enable aws
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h aws/
vault auth list -detailed
vault read sys/auth/aws/tune            # default_lease_ttl 1h, max_lease_ttl 4h
```

## Step 4 — require the X-Vault-AWS-IAM-Server-ID header (replay protection)

Binding logins to a server ID header stops a signed `GetCallerIdentity` request captured for one
Vault (for example a dev server) from being replayed against another. Set it to the DNS name
clients use to reach Vault; this lab uses the reserved example name `vault.example.com`.

```bash
vault write auth/aws/config/client iam_server_id_header_value="vault.example.com"
vault read -format=json auth/aws/config/client | grep -E '"(iam_server_id_header_value|sts_region|sts_endpoint)"'
```

For IAM auth without inferencing, Vault needs **no** AWS credentials of its own, so no
`access_key`/`secret_key` are written here. Only if Vault itself must call AWS APIs (EC2 auth,
IAM inferencing, or resolving role ARNs to unique IDs) configure static credentials or rely on the
instance role; the payload shape is in [`../../config/client-payload.json`](../../config/client-payload.json):

```bash
# Only when Vault itself must call AWS APIs — placeholder credentials, never real ones here.
# vault write auth/aws/config/client \
#   access_key="<AWS_ACCESS_KEY_ID>" \
#   secret_key="<AWS_SECRET_KEY>" \
#   iam_server_id_header_value="vault.example.com"
```

## Step 5 — create an IAM role with an explicit bound principal and TTLs

```bash
vault write auth/aws/role/dev-role \
  auth_type=iam \
  bound_iam_principal_arn="arn:aws:iam::<AWS_ACCOUNT_ID>:role/<ROLE_NAME>" \
  token_policies="aws-login" \
  token_ttl=1h \
  token_max_ttl=4h \
  resolve_aws_unique_ids=false

vault read auth/aws/role/dev-role
vault list auth/aws/roles               # keys: [dev-role]
```

Why `resolve_aws_unique_ids=false` here: the default (`true`) makes Vault call `iam:GetRole` on the
bound ARN at role-write time, which fails on a local dev server that has no AWS credentials. For a
production role prefer the default (`true`) with Vault holding `iam:GetRole`/`iam:GetUser`, and
keep the ARN free of an IAM role path if you ever set it to `false`
(`arn:aws:iam::<AWS_ACCOUNT_ID>:role/<ROLE_NAME>`). The same role as an HTTP API payload is in
[`../../config/role-dev.json`](../../config/role-dev.json).

## Step 6 — log in from an AWS identity bound to the role (requires AWS)

Run this only where the AWS principal named in `bound_iam_principal_arn` is available as AWS
credentials. Replace the placeholder ARN in Step 5 with your real role (or user) ARN first,
otherwise the login cannot match and Vault returns `permission denied`.

```bash
# Unset VAULT_TOKEN first: the env var takes precedence over the token stored by `vault login`.
unset VAULT_TOKEN

# The AWS CLI credential chain supplies the credentials used to sign GetCallerIdentity.
# header_value must equal the iam_server_id_header_value configured in Step 4.
vault login -method=aws header_value="vault.example.com" role=dev-role

vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"'
# policies includes "default" and "aws-login"; ttl is about 1h
```

The documented CLI flags are `role=`, `header_value=` and `region=` (default `us-east-1`); pass
`region=<AWS_REGION>` when the caller signs for a different STS region:

```bash
vault login -method=aws header_value="vault.example.com" region="<AWS_REGION>" role=dev-role
```

## Step 7 — verify

Return to the operator token and run the read-only checks in
[`../../verify.sh`](../../verify.sh):

```bash
export VAULT_TOKEN="$ROOT_TOKEN"
bash ../../verify.sh
```

## Step 8 — rotate / revoke / tear down

All rotation, revocation and teardown commands (rotate the static key if configured, delete the
role, delete the client config and STS roles, revoke tokens, disable the mount, delete policies)
are in [`../../rotate-revoke.md`](../../rotate-revoke.md). On the dev server, stopping the process
with `Ctrl+C` discards everything because storage is in memory.

## What just happened (why it is designed this way)

- **No secret is stored in the client.** With the IAM method the workload signs an AWS
  `sts:GetCallerIdentity` call with its own AWS credentials (SigV4) and sends it to Vault; Vault
  forwards it to AWS STS, which confirms the caller's identity. The workload never sends its AWS
  secret key to Vault and Vault needs no AWS credentials for plain IAM auth.
- **The bound ARN is the access control.** Only the IAM principal named in
  `bound_iam_principal_arn` (here one role) can obtain a token from `dev-role`. Bind a specific
  role or user ARN; wildcards such as `arn:aws:iam::<AWS_ACCOUNT_ID>:role/*` let every principal
  in the account log in.
- **The server ID header blocks replay.** With `iam_server_id_header_value` set, every login must
  carry the matching `X-Vault-AWS-IAM-Server-ID` header inside the signed request, so a captured
  request cannot be replayed against a different Vault.
- **Short TTLs:** role `token_ttl=1h`, `token_max_ttl=4h`, mount ceiling 1h/4h. Tokens are
  renewable only up to `token_max_ttl`.
- **Least privilege:** the issued token carries only `default` + `aws-login` (login path only);
  workload read policies are attached separately, for example `token_policies="aws-login,app-read-config"`.
