# Basic walkthrough — HCP Vault Dedicated: connect over TLS, store a KV v2 secret, read it with a 15-minute token

This walkthrough drives an **existing** HCP Vault Dedicated cluster from your workstation: you generate a short-lived admin token from the HCP portal, point the Vault CLI at the public endpoint over TLS, enable KV v2 with explicit lease TTLs, write a placeholder secret, upload a read-only policy, and mint a 15-minute application token that can read only that one secret.

**This folder creates nothing in the cloud.** The cluster is provisioned separately via HCP portal or Terraform hcp provider (see `../../config/hcp-vault.tf`). If you do not have a cluster yet, create one in the HCP portal first — the development tier is enough for this walkthrough.

> **Dev server note:** if you only want to practise the Vault CLI commands before pointing at the real cluster, you can rehearse steps 4–8 against `vault server -dev` (**in-memory, local development only**). The `admin` scope routing, TLS endpoint, audit streaming and API restrictions only exist on an HCP Vault Dedicated cluster, so a rehearsal does not prove those.

## Purpose

- Prove you can connect to the managed cluster with TLS verification against the public CA.
- Work from the top-level `admin` scope that HCP Vault Dedicated requires.
- End with the smallest possible read credential: a policy that allows only `read` on `secret/data/app/config` and its metadata, and a token with `-ttl=15m`.

## Prerequisites

- An HCP project with an HCP Vault Dedicated cluster (HCP portal, or Terraform `hcp` provider with `../../config/hcp-vault.tf`).
- An HCP IAM user who can open the cluster page and click **Quick actions** → **Generate token**.
- `vault` CLI (1.x) on `PATH`; `jq` optional for pretty-printing JSON.
- If the cluster uses the **public** endpoint: your workstation's egress IP added to the cluster's IP allow list (**Cluster networking** → **Allow select IPs only**). If it uses the **private** endpoint: a network path into the HVN (peering or transit gateway).
- A terminal you can keep open for the whole walkthrough — the shell variables below are used across steps.

## Step 1 — Confirm the cluster exists

In the HCP portal open **Vault clusters** and select your cluster. Note two things on the cluster page:

- The endpoint URL behind the **Public** link (or **Private** if public access is disabled): it looks like `https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200`.
- That **Audit logging** is enabled (it is on by default; there is nothing to turn on for basic audit).

If you provision with Terraform instead, apply `../../config/hcp-vault.tf` in your own Terraform working copy (edit the placeholders first) and read the `vault_public_endpoint_url` output.

## Step 2 — Generate an admin token

On the cluster page click **Quick actions** → **Generate token** → **Copy**.

- The token carries the `hcp-root` policy, has full access to the `admin` scope, and expires after **6 hours**.
- Do not paste it into files, tickets or chat. Keep it in your shell or a password manager. Do not edit the `hcp-root` policy.

## Step 3 — Point the Vault CLI at the cluster

```bash
export VAULT_ADDR="https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200"
export VAULT_TOKEN="<ADMIN_TOKEN>"
```

Now select the top-level `admin` scope for this shell: **set the `VAULT_NAMESPACE` environment variable to `admin`** (for example in your shell profile or session configuration) before running any Vault command. Every request from HCP Vault Dedicated is served from that scope; the platform root scope is not customer-accessible.

The endpoint certificate is issued by a public CA, so the CLI verifies it with the operating system trust store. If you sit behind a TLS-inspecting corporate proxy, point `VAULT_CACERT` at your proxy's CA bundle instead of disabling verification.

## Step 4 — Check the connection

```bash
vault status
```

Expect `Initialized true`, `Sealed false`, and an active node (HA Mode `active`; a standby node prints `standby` and is also healthy). Sealing is automatic and managed by HashiCorp — you never run `vault operator unseal` against this cluster.

## Step 5 — Enable KV v2 with explicit TTLs and write a placeholder secret

Run the commands one by one, or run `bash ../../config/app-setup.sh` (which performs steps 5 through 7 and stops if `VAULT_ADDR` or `VAULT_TOKEN` is unset).

```bash
# Skip the enable line if secret/ already exists (some cluster templates pre-create it);
# in that case run only the tune command below.
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/app/config username="<DB_USERNAME>" password="<DB_PASSWORD>"
```

- `secret/` is now a KV v2 mount. KV v2 issues no leases; the mount TTLs are still set explicitly so anything mounted beneath it inherits sane limits.
- The stored values are placeholders. Never write a real credential in a walkthrough.
- Read it back without printing the values:
  ```bash
  vault kv metadata get secret/app/config
  ```
  Expect a `current_version` of `1`. Never paste real secret data into tickets.

## Step 6 — Upload the read-only policy

```bash
vault policy write app-read-config ../../policies/app-read-config.hcl
vault policy read app-read-config
```

The policy grants only `read` on `secret/data/app/config` (the KV v2 data path) and `secret/metadata/app/config` (the metadata path). It grants no `create`, `update`, `delete`, `list` or any privileged capability.

## Step 7 — Mint a 15-minute application token

```bash
vault token create -policy=app-read-config -ttl=15m -display-name=app-config-reader
```

- The command prints the token once, plus its `accessor`. Record them as `<APP_TOKEN>` and `<APP_TOKEN_ACCESSOR>` in your notes — do not commit them.
- `-ttl=15m` is the whole lifetime; there is no renewal configured for this demonstration token. Applications in production should get tokens from an auth method (AppRole, JWT/OIDC) with role-level `token_ttl` and `token_max_ttl`.

## Step 8 — Prove least privilege with the application token

```bash
export VAULT_TOKEN="<APP_TOKEN>"
vault kv get -format=json secret/app/config | jq -r '.data.data | keys'
```

Expect only the key names (`password`, `username`), never values in your shell history. Then try something outside the policy and confirm it is refused:

```bash
vault kv put secret/app/config username="<DB_USERNAME>" password="<DB_PASSWORD>"
# Expect: permission denied (the policy has read only)
```

Switch back to the admin token for the verification step:

```bash
export VAULT_TOKEN="<ADMIN_TOKEN>"
```

## Step 9 — Confirm where audit logs and metrics go

Audit logging is already enabled on the cluster. To keep the trail outside HCP, open the cluster in the HCP portal and configure audit log streaming (CloudWatch, Datadog, Elasticsearch, Grafana, HTTP, New Relic or Splunk) and, if you want metrics pushed rather than scraped, metrics streaming. The same settings exist in Terraform as `audit_log_config` and `metrics_config` on `hcp_vault_cluster`.

Because `/sys/metrics` remains available on the cluster, you can also confirm the active node answers metrics with your admin token. The Vault CLI attaches the scope header derived from `VAULT_NAMESPACE` automatically:

```bash
vault read -format=json sys/metrics | head -c 400; echo
```

Expect a JSON document of gauge and counter samples. A raw HTTP client must send the same scope header itself. Production monitoring should use a dedicated short-lived token with only `read` on `sys/metrics` — see [../../README.md](../../README.md) and [`../../verify.sh`](../../verify.sh) for the checks this repository runs.

## Step 10 — Verify

Run the read-only verification script with the admin token still exported:

```bash
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) checks, without printing any secret value or token:

- the cluster reports initialised and unsealed;
- `secret/` exists as a KV v2 mount;
- `app-read-config` exists and contains only read rules for `secret/data/app/config` and `secret/metadata/app/config`;
- `secret/app/config` has version metadata;
- your current token's policies and TTL (metadata only).

## Step 11 — Rotate, revoke and tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md) for the full procedures. The short version for what you created here:

```bash
# Revoke the 15-minute application token by accessor
vault token revoke -accessor <APP_TOKEN_ACCESSOR>

# Destroy the placeholder secret and its metadata (destructive)
vault kv metadata delete secret/app/config

# Remove the policy and the mount if you created them for this walkthrough (destructive)
vault policy delete app-read-config
vault secrets disable secret/
```

The admin token needs no revocation command: it expires within 6 hours. Delete it from your shell (`unset VAULT_TOKEN`) when you are done, and generate a new one from the HCP portal the next time you need it. Deleting the cluster itself is done in the HCP portal or with Terraform — see [`../../rotate-revoke.md`](../../rotate-revoke.md).

## What just happened

- You connected to a HashiCorp-managed Vault Enterprise cluster over HTTPS with a publicly trusted certificate and worked inside the top-level `admin` scope.
- You created a KV v2 mount with explicit `default_lease_ttl` and `max_lease_ttl`, and stored a placeholder secret at `secret/app/config`.
- You separated the two credentials by lifetime and blast radius: the admin token (`hcp-root`, 6-hour fixed TTL, full `admin` scope access, break-glass only) and the application token (`app-read-config`, 15-minute TTL, read-only on one secret).
- You saw that HCP service principals are HCP management-plane identities and not Vault auth; any real application should authenticate with a Vault auth method such as AppRole or JWT/OIDC and receive short-lived tokens.
- You confirmed audit logging is on by default and learned that logs and metrics leave HCP only when you configure streaming targets in the portal or Terraform.
