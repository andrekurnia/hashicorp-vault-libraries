# AWS auth method — IAM and EC2 identities logging in to Vault without stored secrets

`auth/aws/` shows how AWS workloads authenticate to Vault using their existing AWS identity: the
workload signs an AWS `sts:GetCallerIdentity` request with its own credentials, Vault validates it
with AWS STS, and returns a short-lived Vault token bound to the IAM principal.

- **Vault edition:** Vault Community Edition (OSS). Works on every edition.
- **Minimum Vault version:** Vault 1.15+ for the CLI shown (the auth method exists in all 1.x
  releases; several legacy AWS auth URLs were deprecated effective Vault 1.7).
- **Mount path used here:** `auth/aws/` (the default).

## What it is

The AWS auth method lets an AWS IAM principal (role, instance profile, user, federated role) or an
EC2 instance exchange its **AWS identity** for a Vault token. No AWS secret is stored in Vault for
plain IAM auth, and no Vault credential is stored on the workload: the workload already has AWS
credentials from its environment (instance profile, ECS task role, Lambda role, environment
variables or shared credentials file) and uses them to prove who it is.

| Concept | One-line meaning |
|---|---|
| `auth_type=iam` | Client signs `sts:GetCallerIdentity` (SigV4); Vault validates it with AWS STS. Recommended. |
| `auth_type=ec2` | EC2 instance presents its signed instance identity document (PKCS#7); no AWS credentials involved. |
| `bound_iam_principal_arn` | The IAM principal(s) allowed to log in to an `iam` role. The core constraint. |
| `iam_server_id_header_value` | Required `X-Vault-AWS-IAM-Server-ID` value that binds a signed login to one Vault (replay protection). |
| `auth/aws/config/sts/<account_id>` | Cross-account ("satellite") settings: the IAM role (`sts_role`) Vault assumes in another AWS account to validate principals there. |
| `resolve_aws_unique_ids` | When true (default), Vault resolves the bound ARN to an AWS unique ID via `iam:GetRole`/`iam:GetUser`. |

## When to use it / When NOT to use it

### When to use it

- **AWS workloads** (EC2, ECS, EKS pods with IRSA, Lambda, EC2 Image Builder, …) that need Vault
  tokens without distributing a static AppRole secret or a certificate.
- **Cross-account access:** workloads in satellite AWS accounts validated through
  `auth/aws/config/sts/<account_id>`.
- **Replacing long-lived Vault tokens on AWS machines** with tokens bound to the IAM role the
  machine already runs as.

### When NOT to use it

- **Non-AWS workloads.** Use [Kubernetes](../kubernetes/README.md), [JWT](../jwt/README.md),
  [GCP](../gcp/README.md), [Azure](../azure/README.md) or [AppRole](../approle/README.md).
- **Humans.** It is a machine identity method; use [OIDC](../oidc/README.md) or
  [LDAP](../ldap/README.md) for people.
- **When you cannot keep AWS trust precise.** Binding `arn:aws:iam::<AWS_ACCOUNT_ID>:role/*` or an
  account-wide wildcard lets every principal in the account log in; bind exact ARNs.
- **When Vault cannot reach AWS STS/IAM.** Role resolution, EC2 auth and cross-account STS need
  outbound network access from Vault to AWS endpoints.

## How it works

```
   AWS workload (EC2 / ECS / Lambda / EKS pod)                AWS STS
        │  has AWS credentials from its environment               ▲
        │  signs sts:GetCallerIdentity with SigV4                 │ 2. validates signature,
        │  1. POST /v1/auth/aws/login                              │    returns caller ARN
        │     role=dev-role, iam_request_url/body/headers         │
        ▼                                                         │
 ┌──────────────────────────────────────────────────────────┐    │
 │ Vault · aws/ auth mount                                   │    │
 │   role dev-role: auth_type=iam                            │────┘
 │     bound_iam_principal_arn = arn:aws:iam::<ACCT>:role/X   │
 │     token_policies=[default, aws-login], ttl=1h, max=4h   │
 │   config/client: iam_server_id_header_value=<vault dns>    │
 │   config/sts/<account_id>: sts_role (cross-account only)   │
 └────────────────────────────────────────────────────────────┘
        │ 3. caller ARN matches a bound role (and header matches) → mint token
        ▼
   Vault token: policies=[default, aws-login], ttl=1h, max_ttl=4h
```

**The two auth types:**

- **`iam` (recommended).** The client signs a `GetCallerIdentity` query with SigV4 and sends the
  signed request to Vault. Vault reconstructs and forwards it to AWS STS; AWS itself validates the
  signature and returns the caller's ARN. Vault matches that ARN against the role's
  `bound_iam_principal_arn`. Works anywhere the workload has AWS credentials, including ECS,
  Lambda, EKS IRSA and EC2. The Vault docs state the `iam` method is the recommended approach.
- **`ec2` (legacy).** An EC2 instance fetches its instance identity document (PKCS#7 signature or
  RSA-2048 signature) from the instance metadata service and posts it to `auth/aws/login`. Vault
  validates it and checks EC2 constraints (`bound_ami_id`, `bound_account_id`, `bound_region`,
  `bound_vpc_id`, `bound_subnet_id`, `bound_iam_role_arn`, `bound_iam_instance_profile_arn`,
  `bound_ec2_instance_id`, role tags). Only works from EC2 instances, and Vault needs AWS
  credentials to call `ec2:DescribeInstances` (and `iam:GetInstanceProfile` if bound by instance
  profile). Login is `vault write auth/aws/login role=<role> pkcs7=$SIGNATURE` (note `vault
  write`, not `vault login -method=aws`).

**About STS:** role `auth_type` accepts exactly two values, `iam` and `ec2` — there is no
`auth_type=sts` role. "STS" appears in two real places: (1) Vault validates every IAM login by
calling AWS STS `GetCallerIdentity`; (2) for principals in **another** AWS account, configure the
role Vault should assume in that account with `auth/aws/config/sts/<account_id>` (`sts_role`, plus
optional `external_id`), and Vault uses those assumed credentials to validate the login.

**Role constraints and TTLs:** every role needs at least one constraint that applies to its
`auth_type`. For `iam` that is normally `bound_iam_principal_arn` (comma-separated list or JSON
array; trailing wildcards allowed). Token settings are `token_policies`, `token_ttl` and
`token_max_ttl` (`policies`, `ttl`, `max_ttl` are deprecated aliases).

## Prerequisites

- **Edition:** OSS or Enterprise; no license needed.
- **Version:** Vault 1.15+ for the CLI shown; legacy AWS auth paths deprecated effective Vault 1.7.
- **For the operator setup steps:** only a Vault you control (the in-memory dev server is enough —
  **in-memory, local development only**).
- **For an actual IAM login:**
  - AWS credentials on the client for an IAM principal whose ARN matches the role's
    `bound_iam_principal_arn` (environment, shared credentials file, instance profile, ECS task
    role — in that order).
  - Network access from Vault to AWS STS (and to IAM if `resolve_aws_unique_ids=true` at role
    creation).
  - Vault credentials of its own only for EC2 auth, inferencing, or ARN resolution: either static
    `access_key`/`secret_key` in `auth/aws/config/client` or the instance role Vault runs as.
  - Across accounts: `sts:AssumeRole` permission on the Vault-side identity and a trust policy on
    the satellite-account role that trusts the Vault-side account.
- **Tools:** `vault`, `jq` optional.

## Step-by-step walkthrough

The full runnable operator sequence is in [`examples/basic/README.md`](examples/basic/README.md).
Summary:

```bash
export VAULT_ADDR="<VAULT_ADDR>"       # local dev: http://127.0.0.1:8200
export VAULT_TOKEN="<ROOT_TOKEN>"      # operator token

# 1. Least-privilege policies
vault policy write aws-login policies/aws-login.hcl   # what workloads receive after login
vault policy write aws-admin policies/aws-admin.hcl   # operator: roles, client config, STS roles

# 2. Enable and tune the mount (explicit TTL ceiling)
vault auth enable aws
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h aws/

# 3. Require the replay-protection header (use the DNS name clients call Vault by)
vault write auth/aws/config/client iam_server_id_header_value="<VAULT_DNS_NAME>"

# 4. Create an IAM role bound to one principal, with explicit TTLs
vault write auth/aws/role/dev-role \
  auth_type=iam \
  bound_iam_principal_arn="arn:aws:iam::<ACCOUNT_ID>:role/<ROLE_NAME>" \
  token_policies="aws-login" \
  token_ttl=1h \
  token_max_ttl=4h

# 5. Log in from the workload (AWS credentials already in the environment)
vault login -method=aws header_value="<VAULT_DNS_NAME>" role=dev-role
```

Cross-account access is configured once per satellite account:

```bash
vault write auth/aws/config/sts/<ACCOUNT_ID> \
  sts_role="arn:aws:iam::<ACCOUNT_ID>:role/<VAULT_VALIDATOR_ROLE>"
# Optional external_id for tighter trust:
# vault write auth/aws/config/sts/<ACCOUNT_ID> \
#   sts_role="arn:aws:iam::<ACCOUNT_ID>:role/<VAULT_VALIDATOR_ROLE>" \
#   external_id="<EXTERNAL_ID>"
```

If Vault itself must call AWS APIs (EC2 auth, inferencing, or ARN resolution), give it credentials:

```bash
vault write auth/aws/config/client \
  access_key="<AWS_ACCESS_KEY_ID>" \
  secret_key="<AWS_SECRET_KEY>" \
  iam_server_id_header_value="<VAULT_DNS_NAME>"
```

Without `access_key`/`secret_key`, Vault falls back to its environment credentials
(`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` per the docs) and then to the EC2 instance role it
runs under.

Files in this folder:

| File | Purpose |
|---|---|
| [`policies/aws-login.hcl`](policies/aws-login.hcl) | Login policy for workloads (`auth/aws/login` create + update) |
| [`policies/aws-admin.hcl`](policies/aws-admin.hcl) | Operator: roles, client config, rotate-root, STS roles |
| [`config/client-payload.json`](config/client-payload.json) | `POST /v1/auth/aws/config/client` payload shape with placeholders |
| [`config/role-dev.json`](config/role-dev.json) | `POST /v1/auth/aws/role/dev-role` payload shape (IAM role) |

## Verification

With an operator token after the walkthrough:

```bash
vault read sys/auth/aws/tune
# default_lease_ttl 1h, max_lease_ttl 4h

vault read -format=json auth/aws/config/client | grep -E '"(iam_server_id_header_value|sts_region)"'
# iam_server_id_header_value set to the value clients send as header_value=

vault list auth/aws/roles
# Keys
# ----
# dev-role

vault read auth/aws/role/dev-role
# auth_type iam, bound_iam_principal_arn [arn:aws:iam::<ACCOUNT_ID>:role/<ROLE_NAME>],
# resolve_aws_unique_ids, token_policies [default aws-login] (plus aws-login), token_ttl, token_max_ttl
```

Run the scripted checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

Expected output shape: `[OK] policy aws-login exists`, `[OK] policy aws-admin exists`,
`[OK] auth/aws/ mount present`, `[OK] iam_server_id_header_value is set`,
`[OK] aws role dev-role exists`, plus tune, client config, role metadata, current-token and
capability lines, and `All auth/aws checks completed.` Missing policies, mount, header value or
role print `[FAIL]` and exit non-zero.

## Rotation and revocation

- **Tokens:** `vault token revoke -accessor "<ACCESSOR>"` or
  `vault token revoke -prefix "auth/aws/login"` for every token the mount issued.
- **Bound principal:** rewrite the role with the new `bound_iam_principal_arn` (or delete and
  recreate it). `auth_type` is immutable on an existing role.
- **Replay header:** update `iam_server_id_header_value` and roll clients to the new `header_value=`.
- **Static Vault credentials:** `vault write -f auth/aws/config/rotate-root` rotates the access key
  Vault stores; the IAM user must have no other access keys.
- **Full removal:** delete the role, delete `auth/aws/config/client`, delete STS roles, disable the
  mount (`vault auth disable aws/`), delete the policies.

Full commands: [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `unable to resolve ARN ... to internal ID` when writing a role | `resolve_aws_unique_ids` defaults to `true` and Vault cannot call `iam:GetRole`/`iam:GetUser` (no AWS credentials or no network) | Give Vault IAM read credentials, or set `resolve_aws_unique_ids=false` (then omit any role path from the ARN) |
| Login fails with `permission denied` | Caller ARN does not match `bound_iam_principal_arn`, or the role name is wrong | Compare the caller ARN (for example `aws sts get-caller-identity`) with `vault read auth/aws/role/<role>` |
| Login fails although the ARN matches | Client did not send `X-Vault-AWS-IAM-Server-ID`, or `header_value=` differs from `iam_server_id_header_value` | Pass the same value: `vault login -method=aws header_value="<VAULT_DNS_NAME>" role=<role>` |
| Role write rejected: `changing resolve_aws_unique_ids from true to false is not allowed` | Field is immutable in that direction once resolved | Delete the role and recreate it with `resolve_aws_unique_ids=false` |
| Role write rejected: `unrecognized auth_type` | Used a value other than `iam` or `ec2` (for example `sts`) | Use `auth_type=iam`; configure cross-account trust with `auth/aws/config/sts/<account_id>` |
| Login fails for a role in another AWS account | No `sts_role` configured for the caller's account, or the trust policy does not allow Vault's account to assume it | Configure `auth/aws/config/sts/<ACCOUNT_ID>` and fix the role trust policy / `sts:AssumeRole` permission |
| `ExpiredToken` / signature errors from STS | Client AWS credentials are expired or the signing region does not match the STS endpoint | Refresh credentials; pass `region=<AWS_REGION>` (default `us-east-1`) |
| EC2 login fails with SHA-1 or certificate errors | `/rsa2048` signature flow uses a format Vault rejects (SHA-1 deprecation) or the instance metadata is not available | Use the IMDSv2 flow to fetch the `pkcs7` document and post it to `auth/aws/login` |

## Security notes

- **Bind exact principals.** `bound_iam_principal_arn` is the whole access decision. Use the
  specific role or user ARN; account-wide wildcards (`arn:aws:iam::<ACCOUNT_ID>:role/*`) let every
  principal in that account log in.
- **Keep `resolve_aws_unique_ids=true` in production** where Vault can call `iam:GetRole`: it binds
  to the AWS unique ID, so deleting and recreating a role with the same name does not inherit
  access.
- **Require the server ID header.** `iam_server_id_header_value` set to Vault's DNS name (and
  passed as `header_value=`) prevents replay of a signed `GetCallerIdentity` request against a
  different Vault.
- **No Vault AWS keys when not needed.** Plain IAM auth without inference needs no credentials in
  `auth/aws/config/client`; if you do store static keys, the IAM user should have only the
  permissions it needs and you should rotate with `auth/aws/config/rotate-root`.
- **Short TTLs:** mount 1h/4h ceiling; role `token_ttl=1h`, `token_max_ttl=4h`. Dangling tokens from
  terminated instances simply expire at `token_max_ttl`.
- **Least privilege:** workloads receive only `default` + `aws-login`; `aws-admin` is for operators.
- **Cross-account:** use `external_id` on `auth/aws/config/sts/<account_id>` when the satellite
  account's role trust policy supports it, and scope the assumed role to the permissions Vault
  needs (STS validation / EC2 describe).
- **Audit and hardening:** see [`operations/audit/README.md`](../../operations/audit/README.md) and
  [`operations/hardening/README.md`](../../operations/hardening/README.md).

## Related

- Use cases: [C1.8 — dynamic AWS credentials](../../use-cases/common/C1.8-dynamic-aws-credentials.md),
  [C1.14 — lease, renew and revoke basics](../../use-cases/common/C1.14-lease-renew-revoke-basics.md),
  [C1.15 — token and policy troubleshooting](../../use-cases/common/C1.15-token-policy-troubleshooting.md),
  [M1.5 — Terraform provider: secrets at apply time](../../use-cases/mid/M1.5-terraform-provider-secrets-at-apply.md).
- Sibling auth methods: [gcp](../gcp/README.md), [azure](../azure/README.md),
  [kubernetes](../kubernetes/README.md), [jwt](../jwt/README.md), [approle](../approle/README.md),
  [cert](../cert/README.md), [oidc](../oidc/README.md), [ldap](../ldap/README.md),
  [userpass](../userpass/README.md), [github](../github/README.md).
- Related topics: [secrets/aws](../../secrets/aws/README.md) (dynamic AWS credentials issued by
  Vault), [secrets/identity](../../secrets/identity/README.md), [vault-core](../../vault-core/README.md),
  [integrations/vault-agent](../../integrations/vault-agent/README.md).
