# HCP Vault Dedicated — connect, store secrets, audit and monitor a HashiCorp-managed cluster

**Vault Enterprise** — HCP Vault Dedicated is a HashiCorp-managed service built on Vault Enterprise; HCP Vault Secrets is a separate SaaS secrets app.

**Edition:** Enterprise (HashiCorp-managed) · **Cluster version:** chosen by you at provisioning time and upgraded by HashiCorp; the Vault CLI/API behaviour matches the corresponding Vault Enterprise version (for example 1.17+).

## What it is

HCP Vault Dedicated is a Vault Enterprise cluster that HashiCorp runs for you in a cloud region (AWS or Azure) inside your HashiCorp Cloud Platform (HCP) project. It runs the same Vault binary, CLI, HTTP API and web UI as self-managed Vault Enterprise, so the day-to-day objects are familiar: auth methods, secrets engines, policies, tokens and leases.

What changes is the boundary of responsibility:

| Area | Managed by HashiCorp | Managed by you |
| --- | --- | --- |
| Hosts, storage (integrated storage only), auto-unseal, backups | Yes | No |
| Minor and major upgrades of the Vault version | Yes (major upgrades configurable) | Schedule choice only |
| Network exposure (public/private endpoint, IP allow list) | Platform | Configuration |
| Audit logging and metrics streaming | Audit logging enabled by default | Which targets receive the logs and metrics |
| Policies, auth methods, secrets engines, tokens, leases | — | Yes |

This folder covers the tasks a Vault operator does against a managed cluster: connecting with TLS, working inside the top-level `admin` scope, storing and reading KV v2 secrets with least-privilege policies, reaching audit logs and metrics through HCP, restricting network access, and knowing which self-managed capabilities are not available.

| File | Purpose |
| --- | --- |
| `policies/app-read-config.hcl` | Least-privilege Vault policy: read one KV v2 secret and its metadata. |
| `config/hcp-vault.tf` | Optional Terraform using the `hcp` provider to provision the cluster — **provisioned separately via HCP portal or Terraform hcp provider**; not needed for the walkthrough. |
| `config/app-setup.sh` | Enables KV v2 with explicit TTLs, writes a placeholder secret, uploads the policy and mints a 15-minute application token. |
| `examples/basic/README.md` | Ordered walkthrough against an existing HCP Vault Dedicated cluster. |
| `verify.sh` | Read-only checks of status, KV mount, policy, token metadata and secret metadata. |
| `rotate-revoke.md` | Rotate the admin token and secrets, revoke tokens and leases, delete resources and the cluster. |

## When to use it

- You want Vault without operating hosts, storage, unsealing, backups and upgrades.
- You need audit logging on by default and a supported way to stream audit logs and metrics to your SIEM and monitoring stack.
- You want to reach Vault over a public endpoint protected by a TLS certificate and an IP allow list, or over a private endpoint inside your HVN.
- You want a small or short-lived deployment (for example the development tier for labs) without building a self-managed cluster.
- Your platform standards already allow a HashiCorp-managed control plane.

## When NOT to use it

- **You need to change the storage backend or reach server diagnostic logs.** HCP Vault Dedicated uses integrated storage only, and Vault server logs are not exposed to customers (support can help). Use self-managed Vault — see [../../vault-core/README.md](../../vault-core/README.md) and [../../operations/raft-ha/README.md](../../operations/raft-ha/README.md).
- **You depend on many cluster-level `/v1/sys` operations or custom external plugins.** Most authenticated `/v1/sys` endpoints are disabled, and external plugins are limited to the Oracle Database secrets engine and HashiCorp partner plugins.
- **You need the TLS certificate auth method or AWS cross-account access out of the box.** Both require a support request to enable.
- **You need a SaaS secrets-sync product rather than a Vault cluster.** That is HCP Vault Secrets, a separate app; this folder does not cover it.
- **Requests will consistently exceed your tier's rate limit.** Small clusters are capped (see the limitations table); upgrade the tier/size or self-host.

## How it works

```text
   Operator / application / CI                           HCP control plane
        |  HTTPS :8200, TLS (public CA)                       |
        |  VAULT_ADDR + token                                 |  HCP portal or Terraform hcp provider:
        |  top-level admin scope selected in the CLI          |   * provision / resize / upgrade the cluster
        v                                                     |   * generate the 6-hour admin token
   +--------------------------------------+                 |   * choose public or private endpoint
   |  HCP Vault Dedicated cluster         | <---------------+   * IP allow list (public endpoint)
   |  Vault Enterprise, managed           |                 |   * audit log + metrics streaming targets
   |  auto-unseal, integrated storage     |                 |
   |  audit logging enabled by default    |                 |
   +------------------+-------------------+                 |
                      | audit logs and metrics stream       |
                      v                                     v
    CloudWatch, Datadog, Elasticsearch, Grafana, HTTP, New Relic, Splunk ...
```

### Endpoints: public or private

- **Public endpoint:** `https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200`. Copy the URL from the **Public** link on the cluster's page in the HCP portal. It is secured with a certificate from a public CA, so the Vault CLI verifies it with the operating system trust store — no custom CA bundle is required. Port `8200` is the standard API port.
- **Private endpoint:** `https://<HCP_VAULT_CLUSTER>.private.hashicorp.cloud:8200`. It is reachable only through private connectivity into your HVN (for example an AWS transit gateway or VPC peering, or Azure VNet peering). Copy the URL from the **Private** link on the cluster page.
- **Default exposure:** the development tier defaults to a public endpoint; production tiers default to a private endpoint. The cluster page in the HCP portal shows which one is active, and Terraform returns them as `vault_public_endpoint_url` and `vault_private_endpoint_url` (the public URL attribute is empty when the public endpoint is disabled).
- **Web UI without public access:** HCP IAM users can open the UI through the portal ("Launch web UI") even when public access is disabled; the portal proxies the connection.
- **Terraform:** `public_endpoint = true|false` on `hcp_vault_cluster` selects the exposure; see `config/hcp-vault.tf`.

### Scopes and the admin token

HCP Vault Dedicated serves every API request from a top-level scope named `admin`; the root scope is reserved for the HashiCorp platform team and is not customer-accessible. The Vault CLI picks the scope from the `VAULT_NAMESPACE` environment variable, so **set `VAULT_NAMESPACE` to `admin` in your shell before you run any command against the cluster**. Without it, commands are evaluated against the root scope and are rejected. The API equivalent is a request header, and the client libraries expose the same setting.

The **admin token** is the bootstrap credential:

1. In the HCP portal open **Vault clusters**, select your cluster, open **Quick actions**, choose **Generate token**, and click **Copy**.
2. It carries the `hcp-root` policy, has full access to the `admin` scope and its child scopes, and **expires after 6 hours**.
3. Use it for initial configuration or emergency access only. Do not edit the `hcp-root` policy: HCP resets it to the default and manual recovery can delay support.
4. For day-to-day access and for applications, enable a proper auth method (for example AppRole or JWT/OIDC — see [../cicd/README.md](../cicd/README.md) and [../../auth/jwt/README.md](../../auth/jwt/README.md)) and issue short-lived tokens with least-privilege policies such as `policies/app-read-config.hcl`.

**HCP service principals are not Vault auth methods.** A service principal is an HCP IAM identity used to automate the HCP management plane — for example so a pipeline can create clusters with the Terraform `hcp` provider or call the HCP API. It does not log in to the Vault API and cannot read secrets. Workloads that need secrets still need a Vault auth method and a Vault token.

### KV v2 on the cluster

KV v2 works exactly as on self-managed Vault. The walkthrough enables it at `secret/` with explicit lease TTLs (`vault secrets enable -path=secret -version=2 kv` followed by `vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/`), writes `secret/app/config`, uploads the read-only policy and mints a 15-minute token. Some cluster templates pre-create a KV v2 mount at `secret/`; in that case skip the `vault secrets enable` line and run only `vault secrets tune`.

### Audit logs and metrics

- **Audit logging is enabled by default** on HCP Vault Dedicated. You do not enable an audit device yourself; instead you decide where the logs go. In the HCP portal open the cluster and configure audit log streaming to one of the supported targets (CloudWatch, Datadog, Elasticsearch, Grafana, HTTP, New Relic, Splunk), or declare the same with Terraform's `audit_log_config` block on `hcp_vault_cluster`.
- **Metrics** are streamed the same way (HCP portal or Terraform `metrics_config`), and the cluster also serves `/v1/sys/metrics` on the active node, which Prometheus can scrape — see [../monitoring/README.md](../monitoring/README.md). `/sys/metrics` is one of the few `/v1/sys` endpoints that stay available.
- **Server diagnostic logs are not exposed.** If you need them, open a support ticket.

### Networking controls

- **Cluster accessibility:** in the HCP portal open the cluster, go to **Cluster networking**, click **Edit**, and choose **Public** or **Private** under **Cluster accessibility**. Changing this changes which endpoint URL answers.
- **IP allow list (public endpoint):** on the same **Cluster networking** screen, enable **Allow select IPs only**, then add addresses one at a time or paste a comma-separated list in CIDR notation. Only routable public addresses are valid. The allow list is disabled by default on new clusters, which means no IP restriction until you turn it on. Keep the operator and runner egress ranges in the list, and remember that a private endpoint does not use the allow list — it relies on private connectivity.
- **Private connectivity:** a private endpoint requires a network path into the cluster's HVN, for example VPC peering or an AWS transit gateway. Workload identity federation from AWS STS to a private cluster needs Vault's OIDC discovery and JWKS endpoints to be reachable, which usually means a small proxy in a connected VPC.

### Differences and limitations compared with self-managed Vault

| Topic | HCP Vault Dedicated behaviour |
| --- | --- |
| Storage | Integrated storage (Raft) only; the storage backend cannot be reconfigured. |
| Unseal | Automatic, managed by HashiCorp with a per-cluster KMS key; you never hold unseal keys. |
| Upgrades | HashiCorp performs minor and major upgrades; major upgrades follow the `major_version_upgrade_config` you set (automatic, scheduled or manual). |
| Backups | Managed by HashiCorp. |
| `/v1/sys` API | Most authenticated endpoints under `/v1/sys` are unavailable; documented exceptions are `/sys/leader`, `/sys/metrics` and `/sys/seal-status`. Ordinary operations (auth methods, secrets engines, policies, tokens) work as usual through their normal API paths. |
| Server logs | Not accessible; open a support ticket for help troubleshooting. |
| Audit devices | Audit logging is on by default and streamed through HCP; you do not manage file audit devices on the cluster. |
| TLS certificate auth | Not available by default; submit a support request to enable it. |
| AWS cross-account access | Not available by default for the AWS auth method and AWS secrets engine; submit a support request. |
| External plugins | Only the Oracle Database secrets engine and HashiCorp partner plugins are available. |
| Rate limits | Depends on tier and size. At the time of writing: development (1 node) 60 RPS; small (3 nodes) 400 RPS on Essentials and Standard; medium and large clusters have no published limit. Exceeding the limit returns a rate limit quota error. |
| Scaling down | You can scale up or down through the HCP portal or Terraform, but you cannot scale a cluster down to the development tier. |
| Admin credential | Token with the `hcp-root` policy, 6-hour TTL, full access to the `admin` scope, no access to the platform root scope. |

### Provisioning the cluster

The cluster is **provisioned separately via HCP portal or Terraform hcp provider** — nothing in this repository creates cloud resources. `config/hcp-vault.tf` is a short reference: it declares an `hcp_hvn` network, an `hcp_vault_cluster` with an explicit tier, endpoint exposure and IP allow list, and outputs for the endpoint URLs. It is marked `prevent_destroy`; remove that block before destroying a cluster on purpose.

## Prerequisites

- An HCP organization and project with an HCP Vault Dedicated cluster already provisioned (HCP portal or Terraform `hcp` provider; see `config/hcp-vault.tf`).
- An HCP IAM user who can open the cluster in the HCP portal and generate an admin token, or an existing Vault token issued by a supported auth method.
- `vault` CLI on `PATH` (a recent 1.x release); `jq` optional.
- Network reachability: your client's public egress IP allowed by the IP allow list if you use the public endpoint, or a private path into the HVN if you use the private endpoint.
- **Dev server is not a substitute for HCP.** You can rehearse the Vault CLI calls in `config/app-setup.sh` against `vault server -dev` (in-memory, local development only) to learn the commands, but the `admin` scope routing, managed audit streaming, networking controls and API restrictions only exist on an HCP cluster.

## Step-by-step walkthrough

The full ordered commands are in [`examples/basic/README.md`](examples/basic/README.md). Summary:

1. **Generate an admin token.** In the HCP portal: **Vault clusters** → your cluster → **Quick actions** → **Generate token** → **Copy**. It expires after 6 hours.
2. **Export the connection settings** in your shell:
   ```bash
   export VAULT_ADDR="https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200"
   export VAULT_TOKEN="<ADMIN_TOKEN>"
   ```
   Then set the `VAULT_NAMESPACE` environment variable to `admin` for that shell so requests target the top-level `admin` scope (see "Scopes and the admin token").
3. **Check the connection:** `vault status` should report the cluster as initialised and unsealed.
4. **Prepare KV v2, the placeholder secret, the policy and an application token.** Either run the script:
   ```bash
   bash config/app-setup.sh
   ```
   or run the individual commands from the walkthrough: `vault secrets enable -path=secret -version=2 kv`, `vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/`, `vault kv put secret/app/config username="<DB_USERNAME>" password="<DB_PASSWORD>"`, `vault policy write app-read-config policies/app-read-config.hcl`, `vault token create -policy=app-read-config -ttl=15m -display-name=app-config-reader`.
5. **Use the 15-minute application token** for reads instead of the admin token; the policy grants only `read` on `secret/data/app/config` and `secret/metadata/app/config`.
6. **Route audit logs and metrics somewhere durable** in the HCP portal (cluster → audit log streaming / metrics streaming) or with Terraform `audit_log_config` and `metrics_config`.
7. **Restrict access** — keep the public endpoint only if you need it, keep the IP allow list current, or switch to a private endpoint and reach it through private connectivity.

## Verification

```bash
export VAULT_ADDR="https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200"
export VAULT_TOKEN="<ADMIN_TOKEN>"
# (VAULT_NAMESPACE set to admin in this shell)

vault status
# Expect: Initialized true, Sealed false, HA Mode active (or standby)

vault secrets list
# Expect: secret/ with TYPE kv; if the mount is pre-created, confirm it exists

vault policy read app-read-config
# Expect: read-only rules for secret/data/app/config and secret/metadata/app/config

vault kv metadata get secret/app/config
# Expect: version metadata (current_version, versions); no secret values are printed

vault token lookup
# Expect: your token's policies, ttl and expire_time — never share the token value
```

Run the read-only checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

It verifies that the cluster is initialised and unsealed, that `secret/` is a KV v2 mount, that the policy exists and is read-only, that `secret/app/config` has version metadata, and prints only token metadata (policies are not printed as values, and no secret data is ever shown). Run it with a token that may read policies and mount information (the admin token works; the 15-minute application token cannot read policies and will produce `[FAIL]` lines).

## Rotation and revocation

Summary (full commands in [`rotate-revoke.md`](rotate-revoke.md)):

- **Admin token:** it expires after 6 hours by design. Generate a new one in the HCP portal when needed (Quick actions → Generate token); there is no long-lived admin credential to rotate. Reduce reliance on it by moving day-to-day work to a real auth method with short-lived tokens.
- **Application tokens:** `vault token revoke -accessor <ACCESSOR>`; tokens minted with `-ttl=15m` also expire on their own.
- **Secret values:** `vault kv put secret/app/config ...` writes a new version; `vault kv delete secret/app/config` soft-deletes the latest version; `vault kv metadata delete secret/app/config` destroys all versions and metadata (destructive).
- **Policy:** rewrite with `vault policy write app-read-config policies/app-read-config.hcl`; remove with `vault policy delete app-read-config`.
- **Leases:** `vault lease revoke -prefix <path>` for any dynamic secrets engines you add.
- **Cluster:** deleting an HCP Vault Dedicated cluster is done in the HCP portal or with Terraform (remove the `prevent_destroy` lifecycle block first). It is destructive and irreversible.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `permission denied` on every command, even `vault status` details | The shell is not targeting the top-level `admin` scope | Set the `VAULT_NAMESPACE` environment variable to `admin` in that shell and retry (see "Scopes and the admin token"). |
| `connection refused`, `timeout` or `no such host` against the public URL | Public endpoint disabled, IP allow list does not include your egress IP, or the URL is mistyped | Check **Cluster networking** in the HCP portal, confirm the **Public** link URL and the allow list, and test from the machine that will run the commands. |
| `certificate verify failed` / `x509` errors | You are using the wrong hostname (for example an IP address) or a corporate TLS-inspecting proxy | Use the exact endpoint URL from the HCP portal; trust your corporate proxy's CA through `VAULT_CACERT` if one is in the path. |
| `connection timeout` against the private URL | No private network path into the HVN | Establish peering or a transit gateway connection and resolve the private URL through that path, or temporarily enable the public endpoint with an IP allow list. |
| Token stops working after about 6 hours | Admin tokens have a fixed 6-hour TTL | Generate a new admin token in the HCP portal, and move automation to a supported auth method. |
| `vault secrets enable -path=secret -version=2 kv` fails with `path is already in use` | The cluster template already created a KV v2 mount at `secret/` | Skip the enable step and run only `vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/`. |
| `rate limit quota exceeded` | Requests exceed the tier and size limit | Slow down or batch requests, or scale the cluster tier/size up in the HCP portal or Terraform. |
| A `/v1/sys/...` call returns 404/403 although it works on self-managed Vault | Most authenticated `/v1/sys` endpoints are disabled on HCP Vault Dedicated | Use the documented exceptions (`/sys/leader`, `/sys/metrics`, `/sys/seal-status`) or the HCP portal; server logs are available only through support. |
| Audit events do not appear in your SIEM | No streaming target configured, or the target credentials expired | Configure or repair audit log streaming in the HCP portal or Terraform `audit_log_config`. |

## Security notes

- **Treat the admin token as a break-glass credential.** It has full access to the `admin` scope and expires in 6 hours. Generate it only when needed, keep it in a password manager, never put it in CI or application config, and never edit `hcp-root`.
- **Least privilege for workloads.** `policies/app-read-config.hcl` grants only `read` on one KV v2 data path and its metadata. Applications get tokens minted with `-ttl=15m` (or their own auth method's role TTLs), so a leaked token is short-lived and cannot write or delete.
- **Shrink the network surface.** Prefer a private endpoint inside your HVN. If the public endpoint is required, enable **Allow select IPs only** and keep the list short; the allow list is off by default on new clusters.
- **Know what is not exposed.** Server diagnostic logs are not available, and most `/v1/sys` endpoints are disabled; plan troubleshooting through metrics, audit streaming and support.
- **Audit logging is on — stream it somewhere you control.** Configure at least one audit log target (CloudWatch, Datadog, Elasticsearch, Grafana, HTTP, New Relic or Splunk) so the default audit trail is retained and searchable outside HCP.
- **Service principals stay on the HCP side.** Use HCP service principals only for HCP management-plane automation; they are not Vault identities. Never reuse one as a substitute for a Vault auth method.
- **Know the tier limits.** Rate limits and upgrade behaviour depend on tier and size, and you cannot scale down to the development tier; plan capacity before production traffic.

## Related

- [Use case M1.17 — HCP Vault Dedicated basics](../../use-cases/mid/M1.17-hcp-vault-dedicated-basics.md)
- [Secrets: KV v2](../../secrets/kv/README.md)
- [Integrations: CI/CD OIDC logins](../cicd/README.md)
- [Integrations: monitoring (Prometheus and Grafana)](../monitoring/README.md)
- [Operations: audit devices](../../operations/audit/README.md)
- [Operations: telemetry](../../operations/telemetry/README.md)
- [Operations: Raft HA (self-managed integrated storage)](../../operations/raft-ha/README.md)
- [Vault core — policies, tokens and leases](../../vault-core/README.md)
- [Use case C1.1 — KV v2 versioned secrets with CAS](../../use-cases/common/C1.1-kv-v2-versioned-secrets-cas.md)
- [Use case M1.14 — Prometheus and Grafana telemetry](../../use-cases/mid/M1.14-prometheus-grafana-telemetry.md)
