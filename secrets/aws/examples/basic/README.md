# AWS secrets engine — basic walkthrough

Enable the `aws` secrets engine on a throwaway Vault server, define one `assumed_role` role, write a least-privilege policy, and prove with capability checks that the application token can only read that role's credentials. Everything in Steps 0–8 runs locally and **never calls AWS**.

> **In-memory, local development only.** This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`). Its storage, unseal key and root token live in RAM and vanish when you stop the process. Never point these steps at a shared or production cluster.

## Prerequisites

- Vault CLI 1.15+ on `PATH` (`vault version`).
- A POSIX shell (Git Bash on Windows works).
- `jq` is optional; the commands below use plain `grep`/`awk`.
- Steps 0–8 need no AWS account. Step 10 is reference-only and needs a dedicated **non-production** AWS account if you ever choose to run it.

## Step 0 — Prepare two terminals

```bash
# From the repository root
cd secrets/aws/examples/basic
unset VAULT_ADDR VAULT_TOKEN
```

## Step 1 — Start a throwaway Vault server (Terminal 1)

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
# Storage, unseal key and root token live in RAM and disappear on Ctrl+C.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Leave Terminal 1 running. It prints an `Unseal Key` and a `Root Token`.

## Step 2 — Point the CLI at the dev server (Terminal 2)

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"   # the root token printed by the dev server
vault status
```

`vault status` should report `Initialized true`, `Sealed false`.

## Step 3 — Write the application policy

```bash
vault policy write aws-creds-app ../../policies/aws-creds-app.hcl
vault policy list
```

The policy grants exactly one capability: `read` on `aws/creds/app-readonly`.

## Step 4 — Enable the AWS engine with bounded TTLs

```bash
vault secrets enable -path=aws -default-lease-ttl=1h -max-lease-ttl=24h aws
vault secrets list -detailed | awk 'NR==1 || /^aws\//'
```

`Max TTL` (24h) is the hard ceiling for any lease this mount can ever issue. The mount defaults (1h) are just that — defaults a role can shorten.

## Step 5 — Set the IAM-user lease ceiling

```bash
vault write aws/config/lease @../../config/lease-config.json
vault read aws/config/lease
```

`lease` / `lease_max` (1h / 24h) bound leases issued by `iam_user` roles. STS roles (`assumed_role`, `federation_token`, `session_token`) are governed by their own `default_sts_ttl` / `max_sts_ttl` instead, so this call is free to make now and documents the mount-wide policy.

## Step 6 — Create the roles

```bash
vault write aws/roles/app-readonly @../../config/role-assumed-role.json
vault read aws/roles/app-readonly
vault list aws/roles
```

Expected shape of the read: `credential_type` `assumed_role`, `role_arns` containing the single placeholder role ARN, and the two TTLs you set.

Writing a role is a local operation: Vault validates and stores the role definition and does **not** contact AWS until an application actually requests credentials. That is why this step succeeds on a dev server with placeholder ARNs.

Optionally also create the `iam_user` example role (also stored locally, no AWS call):

```bash
vault write aws/roles/app-iam-user @../../config/role-iam-user.json
vault read aws/roles/app-iam-user
vault list aws/roles
```

## Step 7 — Mint a narrowly scoped application token

```bash
vault token create \
  -policy=aws-creds-app \
  -ttl=15m \
  -display-name=aws-creds-app \
  -field=token > /tmp/aws-app-token

APP_TOKEN="$(cat /tmp/aws-app-token)"
VAULT_TOKEN="$APP_TOKEN" vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable)"'
```

The token lives 15m, carries only `aws-creds-app` (plus `default`), and is written to a file instead of being echoed into scrollback and shell history.

## Step 8 — Prove least privilege with capability checks

```bash
VAULT_TOKEN="$APP_TOKEN" vault token capabilities aws/creds/app-readonly
VAULT_TOKEN="$APP_TOKEN" vault token capabilities aws/roles/app-readonly
VAULT_TOKEN="$APP_TOKEN" vault token capabilities aws/config/root
VAULT_TOKEN="$APP_TOKEN" vault token capabilities sys/leases/renew
```

Expected: `[read]`, then `deny`, `deny`, `deny`. The application token can request credentials for one role and nothing else — it cannot read or edit roles, read root config, or renew leases itself.

## Step 9 — Verify

Run the read-only verification script. It checks the mount, the lease config, the role definitions and the current token's capabilities, and never reads credentials:

```bash
bash ../../verify.sh
```

Detailed expectations and expected output shape are in [`../../verify.sh`](../../verify.sh) and the Verification section of [`../../README.md`](../../README.md). Every check should print `[OK]` (or `[INFO]` for cloud-only items that are not configured on the dev server), and the script ends with `All aws checks completed.`

## Step 10 — Rotate, revoke and tear down

Rotation, lease/token revocation and full teardown commands are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a quick cleanup after this walkthrough:

```bash
vault token revoke "$APP_TOKEN"
rm -f /tmp/aws-app-token
vault delete aws/roles/app-readonly
vault secrets disable aws/
vault policy delete aws-creds-app
```

Then press `Ctrl+C` in Terminal 1 to discard the in-memory dev server.

## Reference only — what a provider-configured setup looks like (not run here)

Steps 0–9 deliberately stop before touching AWS. To actually mint credentials you need a dedicated non-production AWS account: an IAM user for Vault carrying `config/vault-iam-permissions.json`, and a target role trusting that user and carrying permissions like `config/target-role-permissions.json`. The commands below are shown for orientation only; placeholders must be replaced and they are **not** part of this local walkthrough.

```bash
# Reference only — requires a non-production AWS account. NOT executed above.
vault write aws/config/root \
  access_key="<AWS_ACCESS_KEY_ID>" \
  secret_key="<AWS_SECRET_ACCESS_KEY>" \
  region="<AWS_REGION>"

# GET aws/config/root returns access_key and region; secret_key is never returned.
vault read aws/config/root

# Optional: replace the Vault IAM user's key pair; afterwards only Vault knows the secret.
vault write -f aws/config/rotate-root

# What the application runs once root config exists. The CLI prints a table that
# includes secret_key and session_token, so treat the output as a live credential.
VAULT_TOKEN="$APP_TOKEN" vault read aws/creds/app-readonly
```

Expected response of the last command: `access_key`, `secret_key`, `session_token`, `arn` and a lease of 15m (the role's `default_sts_ttl`); renewals are capped at 1h (`max_sts_ttl`).

## What just happened (why it is designed this way)

- **Three nested TTL ceilings.** Mount `max_lease_ttl` (24h) ≥ role `max_sts_ttl` (1h) ≥ role `default_sts_ttl` (15m). Any lease is bounded by the tightest ceiling, so a misconfigured role cannot outlive the mount policy.
- **15 minutes of blast radius.** A stolen STS credential stops working when its session expires. Because AWS cannot revoke an assumed-role session early, the role's `max_sts_ttl` — not Vault lease revocation — is what limits the damage.
- **One path, one capability.** The application policy is `read` on `aws/creds/app-readonly`. Role writes, `aws/config/root` and `rotate-root` stay with operators, so a compromised app token cannot mint broader credentials or redirect Vault at another role.
- **The app never sees the Vault root credential.** Vault holds the single IAM user key pair for the engine; apps get only derived, expiring session credentials.
- **Roles are inert until used.** Creating a role is local configuration; credentials only exist after an explicit `aws/creds` read, which is what makes every issuance auditable and lease-bound.
