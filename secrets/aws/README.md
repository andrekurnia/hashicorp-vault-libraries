# AWS secrets engine — short-lived AWS credentials instead of long-lived IAM keys

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ (the `aws` engine ships with Vault; the `credential_type` role API used here is available in every supported release)

## What it is

The `aws` secrets engine dynamically generates AWS credentials on demand and binds them to a Vault lease with an explicit TTL. Instead of handing static IAM access keys to an application, the application authenticates to Vault, reads `aws/creds/<role>`, and receives a short-lived credential set that stops being renewable when its lease ends.

The engine supports four credential types through the `credential_type` field on a role:

| `credential_type` | What Vault returns | TTL fields that govern it |
| --- | --- | --- |
| `assumed_role` (recommended) | STS session: `access_key`, `secret_key`, `session_token`, `arn` | `default_sts_ttl`, `max_sts_ttl` on the role |
| `federation_token` | Federated user session | `default_sts_ttl`, `max_sts_ttl` on the role |
| `session_token` | STS session for the Vault root credential itself | `default_sts_ttl`, `max_sts_ttl` on the role |
| `iam_user` | A real IAM user plus access key pair | `lease` / `lease_max` in `aws/config/lease` |

This folder uses `assumed_role` as the primary path because it is the least invasive: Vault never creates IAM users, and the permissions the application gets are exactly the permissions of the target role it is allowed to assume.

## When to use it / When NOT to use it

**Use it when**

- An application, CI job or operator outside AWS needs temporary AWS access and you want a lease, an audit trail and automatic expiry.
- You want one Vault role per workload, each scoped to one target IAM role (or one small policy), with short STS TTLs.
- You are replacing static IAM access keys that currently live in environment variables or config files.

**Do not use it when**

- The workload already runs on AWS compute that can obtain credentials natively (IAM role on EC2, ECS task role, EKS pod identity / IRSA). Those are shorter-lived and need no extra hop through Vault.
- The Vault server cannot reach AWS STS / IAM endpoints (network-isolated clusters). The engine needs outbound HTTPS to AWS to mint credentials.
- You need a credential that survives longer than a session. Session credentials expire by design; if a process cannot renew or re-read, fix the process rather than stretching TTLs.

## How it works

```
 application ──(Vault token, policy aws-creds-app)──► Vault: GET aws/creds/app-readonly
                                                        │
                                          role credential_type = assumed_role
                                          role_arns = [ one target IAM role ]
                                                        ▼
                                          AWS STS AssumeRole (session TTL 15m, max 1h)
                                                        │
                        ◄── access_key + secret_key + session_token, lease TTL 15m
```

- Vault authenticates to AWS with the root credentials configured in `aws/config/root` (an IAM user created only for Vault).
- `aws/roles/<name>` stores *what* Vault is allowed to do for that role; writing a role validates and stores configuration and does not call AWS.
- Reading `aws/creds/<name>` (a `GET` in the HTTP API, hence `read` capability) calls AWS STS and returns the temporary credential plus a Vault lease.
- The lease TTL is the credential TTL. When the lease ends, the STS session is already expired; Vault no longer renews it.

## Prerequisites

- Vault OSS 1.15+; `vault` CLI on `PATH`; `jq` optional.
- A throwaway `vault server -dev` instance is enough for the entire local walkthrough (steps 1–7 of `examples/basic/README.md`): enabling the mount, setting lease config, creating roles, writing the policy and capability checks never call AWS.
- Minting real credentials additionally requires a non-production AWS account with:
  - an IAM user for Vault whose permissions follow `config/vault-iam-permissions.json` (`sts:AssumeRole` on the target role only),
  - a target IAM role whose trust policy allows that Vault user to assume it, carrying permissions like `config/target-role-permissions.json`.
- Outbound HTTPS from Vault to AWS STS/IAM endpoints when real credentials are requested.

## Step-by-step walkthrough

The full copy-paste sequence lives in [`examples/basic/README.md`](examples/basic/README.md). In summary, from the repository root:

```bash
# 1. Write the application policy (grants read on aws/creds/app-readonly only)
vault policy write aws-creds-app secrets/aws/policies/aws-creds-app.hcl

# 2. Enable the engine with explicit mount-wide TTL bounds
vault secrets enable -path=aws -default-lease-ttl=1h -max-lease-ttl=24h aws

# 3. Bound iam_user credential leases (applies to iam_user roles; STS roles use role TTLs)
vault write aws/config/lease @secrets/aws/config/lease-config.json

# 4. Create roles from the payloads in config/
vault write aws/roles/app-readonly @secrets/aws/config/role-assumed-role.json
vault read aws/roles/app-readonly

# 5. Mint a narrowly scoped token and prove least privilege
vault token create -policy=aws-creds-app -ttl=15m -display-name=aws-creds-app -field=token
```

Files used:

- [`policies/aws-creds-app.hcl`](policies/aws-creds-app.hcl) — application policy, single path, `read` only.
- [`config/lease-config.json`](config/lease-config.json) — `lease` / `lease_max` payload for `aws/config/lease`.
- [`config/role-assumed-role.json`](config/role-assumed-role.json) — `assumed_role` role with `default_sts_ttl` 15m and `max_sts_ttl` 1h.
- [`config/role-iam-user.json`](config/role-iam-user.json) — optional `iam_user` role with an inline `policy_document`.
- [`config/vault-iam-permissions.json`](config/vault-iam-permissions.json) — IAM policy for the Vault IAM user (assume one role only).
- [`config/target-role-permissions.json`](config/target-role-permissions.json) — example read-only S3 permissions attached to the target role.

Configuring the engine for a real AWS account (`aws/config/root`) is described as a reference-only section at the end of the walkthrough; it is not executed against the dev server.

## Verification

[`verify.sh`](verify.sh) performs read-only checks and never prints `secret_key`, `session_token` or any issued credential:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash secrets/aws/verify.sh
```

Expected output shape:

```
== AWS secrets engine mount ==
Path   Type   Accessor   Default TTL   Max TTL   ...
aws/   aws    aws_xxxx   1h            24h       ...
== Lease configuration (no credentials) ==
  "lease": "1h",
  "lease_max": "24h",
== Role configuration (no credentials) ==
[OK] aws/roles/app-readonly exists
  "credential_type": "assumed_role",
  "default_sts_ttl": ...,
  ...
== Capability probes for current token ==
  aws/creds/app-readonly       -> [read]
  aws/roles/app-readonly       -> deny
All aws checks completed.
```

`aws/config/root` is read as metadata only (`access_key`, `region`): the API never returns `secret_key` after it has been written.

## Rotation and revocation

- **Rotate root credentials:** `vault write -f aws/config/rotate-root` generates a new access key pair for the Vault IAM user and stores it; the secret key is then known only to Vault. It requires that the Vault IAM user has exactly one access key.
- **Revoke leases:** `vault lease revoke <LEASE_ID>` or `vault lease revoke -prefix aws/creds/app-readonly`. For `assumed_role` credentials, revocation removes the Vault lease; the STS session stays valid in AWS until its own TTL expires, which is why `max_sts_ttl` is kept to 1h.
- **Revoke tokens and remove the role/mount:** `vault token revoke`, `vault delete aws/roles/app-readonly`, `vault secrets disable aws/`, `vault policy delete aws-creds-app`.

Every destructive command, in order, is in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault read aws/creds/app-readonly` fails with "unable to assume role" / STS error | `aws/config/root` missing, wrong region, or Vault IAM user lacks `sts:AssumeRole` on the role ARN | Re-check `vault read aws/config/root` and the policy in `config/vault-iam-permissions.json` |
| Role write fails with "role_arns is required" or "role_arns not allowed" | `role_arns` is mandatory for `assumed_role` and prohibited for the other credential types | Set `role_arns` only on `assumed_role` roles |
| Role write fails with "default_sts_ttl cannot be greater than max_sts_ttl" | Role TTLs inverted or above the mount maximum | Keep `default_sts_ttl` <= `max_sts_ttl` and both <= the mount `max_lease_ttl` |
| Application gets `permission denied` reading `aws/creds/...` | Token policy missing, or policy names a different role | `vault token capabilities aws/creds/app-readonly` with the application token; must show `[read]` |
| `vault write aws/roles/...` mentions AWS during `iam_user` role creation | `iam_user` roles validate `iam_groups` / path details against IAM | Use `assumed_role` roles for purely local testing, or configure a sandbox AWS account first |
| `client is not configured` when reading credentials | Engine enabled but `aws/config/root` never written | Configure root credentials against a non-production AWS account (reference section in `examples/basic/README.md`) |
| Leases are longer than expected | Role `max_sts_ttl` or mount `max_lease_ttl` is larger than intended | Lower `max_sts_ttl`, and keep the mount ceiling tight |

## Security notes

- **Short TTLs are the control.** The mount ceiling is 24h, the STS default is 15m and the maximum is 1h. For `assumed_role`, revocation cannot cut a live STS session short, so `max_sts_ttl` is the real blast-radius limiter.
- **One role, one target.** `role_arns` lists a single role ARN and the target role itself carries least-privilege permissions. The app can never assume anything else.
- **The app policy grants one capability.** `read` on `aws/creds/app-readonly`; no role, config, lease or `rotate-root` access. Credential administration stays with operators.
- **Protect `aws/config/root`.** Whoever can write it controls what Vault can do in AWS. After `vault write -f aws/config/rotate-root`, the secret key exists only inside Vault.
- **Audit device.** Enable an audit device so every `aws/creds` read is attributable to a token and entity; the response body is HMAC'd by default.
- **IAM user for Vault is still a static credential.** It is one key pair kept inside Vault rather than many spread across apps, and `rotate-root` should be part of routine operations.

## Related

- [`../azure/README.md`](../azure/README.md) and [`../gcp/README.md`](../gcp/README.md) — the same dynamic-credential pattern for other clouds.
- [`../database/README.md`](../database/README.md) — dynamic database credentials with the same lease model.
- [`../../auth/aws/README.md`](../../auth/aws/README.md) — using AWS IAM as a way to log *in* to Vault (the inverse direction).
- [`../../use-cases/common/C1.8-dynamic-aws-credentials.md`](../../use-cases/common/C1.8-dynamic-aws-credentials.md) — end-to-end use case for this engine.
- [`../../integrations/cicd/README.md`](../../integrations/cicd/README.md) — CI/CD pipelines that read short-lived cloud credentials from Vault.
- [`../../vault-core/README.md`](../../vault-core/README.md) — policies, tokens and leases.
