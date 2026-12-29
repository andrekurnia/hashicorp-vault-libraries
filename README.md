# vault-libraries

Copy-paste-ready HashiCorp Vault templates: configurations, least-privilege policies, runnable
examples, per-topic guides and tiered use-case playbooks. Everything here is static and
placeholder-only — you copy a folder, swap in your own addresses and run it against a cluster
*you* control.

**51 topic folders · 96 policy files · 51 examples · 59 use cases** — see
[Repository counts](#repository-counts) for exact numbers.

- **Edition labels:** OSS topics work on Vault Community Edition; everything Enterprise-only lives
  under an `enterprise/` folder and is marked **Vault Enterprise** in its README.
- **No live infrastructure:** nothing in this repo calls a Vault cluster, cloud API or HSM.
  The only server it ever tells you to start is a throwaway `vault server -dev`
  (**in-memory, local development only**) or a local test cluster you create yourself.

## Folder map

| Folder | Covers |
|---|---|
| [`vault-core/`](vault-core/README.md) | Vault architecture (storage, barrier, seal), init/unseal, token model and lease hierarchy, policy language, audit overview, `vault.hcl` anatomy, dev vs prod, failure modes |
| [`auth/`](auth/approle/README.md) | Auth methods, one folder each: `token`, `approle`, `kubernetes`, `jwt`, `oidc`, `ldap`, `userpass`, `cert`, `aws`, `gcp`, `azure`, `github` |
| [`secrets/`](secrets/kv/README.md) | Secrets engines: `kv` (v2 versioning, metadata, CAS), `pki` (root/intermediate, CRL/OCSP, ACME), `transit` (encrypt/decrypt, rotation, derived keys), `database` (PostgreSQL/MySQL/MSSQL dynamic and static roles), `aws`, `azure`, `gcp` (dynamic cloud credentials), `ssh` (OTP and signed keys), `totp`, `identity` (entities, groups, aliases), `ad` |
| `secrets/enterprise/` | **Vault Enterprise** engines: format-preserving encryption/tokenization, and key-management interoperability (KMS protocol) |
| [`integrations/`](integrations/vault-agent/README.md) | Vault Agent (auto-auth, templates, caching), Agent Injector, Vault Secrets Operator, CSI provider, Terraform provider (`hashicorp/vault`), Consul storage/service registration, CI/CD (GitHub Actions and GitLab OIDC), HCP Vault, monitoring (Prometheus/Grafana) |
| [`operations/`](operations/raft-ha/README.md) | Raft HA, auto-unseal (cloud KMS), snapshot/restore, rekey and root-token rotation, audit devices, telemetry, quotas, upgrades, plugins, hardening, incident runbooks |
| `operations/enterprise/` | **Vault Enterprise** operations: DR failover, performance replicas, multi-tenant namespaces, HSM auto-unseal, HSM-backed key wrapping and rekey ceremony, policy-as-code guardrails (EGP/RGP) |
| [`use-cases/`](use-cases/README.md) | Tiered playbooks: `common/` (20), `mid/` (20), `heavy/` (12 OSS + 7 Enterprise under `heavy/enterprise/`) |
| [`docs/`](docs/decision-matrix.md) | Lookup aids: [decision matrix](docs/decision-matrix.md) (auth method / secrets engine chooser, OSS vs Enterprise, delivery paths) and [CLI cheat sheet](docs/cheatsheet.md) |
| [`tools/`](tools/validate.mjs) | Dependency-free Node scripts: static validator, Markdown link checker, secret-shaped literal scanner |
| `.github/` | CI workflow (static checks, ShellCheck, pinned `vault policy fmt`, dev-server smoke test), issue and pull request templates, `CODEOWNERS` |

Project files at the root: [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md),
[CHANGELOG.md](CHANGELOG.md), [LICENSE](LICENSE).

Every topic folder follows the same layout:

```
<topic>/
  README.md              # what it is, when (not) to use it, flow, prerequisites, walkthrough,
                         # verification, rotation/revocation, troubleshooting, security notes
  policies/*.hcl         # least-privilege, commented policies
  config/                # vault.hcl snippets, JSON payloads, YAML, Helm values, systemd units, scripts
  examples/basic/README.md
  verify.sh              # read-only checks (never prints secret values)
  rotate-revoke.md       # rotate, revoke and disable everything created here
```

## What do I want to achieve?

| I want to… | Start here |
|---|---|
| Understand how Vault stores, seals and leases data | [vault-core/](vault-core/README.md) |
| Store and version static configuration | [secrets/kv/](secrets/kv/README.md) |
| Issue internal TLS certificates | [secrets/pki/](secrets/pki/README.md) |
| Encrypt/decrypt data without the app seeing keys | [secrets/transit/](secrets/transit/README.md) |
| Give a service short-lived database credentials | [secrets/database/](secrets/database/README.md) |
| Generate short-lived AWS / Azure / GCP credentials | [secrets/aws/](secrets/aws/README.md), [secrets/azure/](secrets/azure/README.md), [secrets/gcp/](secrets/gcp/README.md) |
| Let a service log in with no static secret | [auth/approle/](auth/approle/README.md), [auth/kubernetes/](auth/kubernetes/README.md), [auth/jwt/](auth/jwt/README.md), [auth/cert/](auth/cert/README.md) |
| Let humans log in with SSO / directory credentials | [auth/oidc/](auth/oidc/README.md), [auth/ldap/](auth/ldap/README.md), [auth/userpass/](auth/userpass/README.md) |
| Authenticate machines using their cloud identity | [auth/aws/](auth/aws/README.md), [auth/gcp/](auth/gcp/README.md), [auth/azure/](auth/azure/README.md) |
| Manage SSH access to hosts | [secrets/ssh/](secrets/ssh/README.md) |
| Enroll and validate TOTP codes | [secrets/totp/](secrets/totp/README.md) |
| Map identities across auth methods | [secrets/identity/](secrets/identity/README.md) |
| Deliver secrets to apps on VMs or in Kubernetes | [integrations/vault-agent/](integrations/vault-agent/README.md), [integrations/agent-injector/](integrations/agent-injector/README.md), [integrations/vault-secrets-operator/](integrations/vault-secrets-operator/README.md), [integrations/csi-provider/](integrations/csi-provider/README.md) |
| Manage Vault with Terraform | [integrations/terraform/](integrations/terraform/README.md) |
| Get short-lived credentials in CI/CD | [integrations/cicd/](integrations/cicd/README.md) |
| Run Vault in production with HA and backups | [operations/raft-ha/](operations/raft-ha/README.md), [operations/snapshot-restore/](operations/snapshot-restore/README.md) |
| Remove manual unseal | [operations/auto-unseal/](operations/auto-unseal/README.md) |
| Rotate unseal keys or the root token | [operations/rekey/](operations/rekey/README.md) |
| Capture tamper-evident audit logs | [operations/audit/](operations/audit/README.md) |
| Monitor Vault with Prometheus and Grafana | [operations/telemetry/](operations/telemetry/README.md), [integrations/monitoring/](integrations/monitoring/README.md) |
| Limit request rates | [operations/quotas/](operations/quotas/README.md) |
| Upgrade, harden or respond to an incident | [operations/upgrades/](operations/upgrades/README.md), [operations/hardening/](operations/hardening/README.md), [operations/runbooks/](operations/runbooks/README.md), [operations/plugins/](operations/plugins/README.md) |
| Follow an end-to-end playbook | [use-cases/README.md](use-cases/README.md) |
| Choose an auth method, secrets engine or delivery path | [docs/decision-matrix.md](docs/decision-matrix.md) |
| Look up a CLI command quickly | [docs/cheatsheet.md](docs/cheatsheet.md) |
| Contribute, report a security problem or see what changed | [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), [CHANGELOG.md](CHANGELOG.md) |

## Quick start (local, throwaway)

Requires Docker and the `vault` CLI (1.15+ recommended).

```bash
# 1. Start a single in-memory dev server — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
#    Every secret, policy and token disappears when the container stops.
docker run --rm --cap-add=IPC_LOCK \
  -e 'VAULT_DEV_ROOT_TOKEN_ID=<DEV_ROOT_TOKEN>' \
  -p 8200:8200 --name vault-dev \
  hashicorp/vault:1.19 vault server -dev -dev-listen-address=0.0.0.0:8200

# 2. In a second shell: point the CLI at it and authenticate with the placeholder token.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
vault status

# 3. Apply the first example (vault-core): policy, KV v2, placeholder secret.
vault policy write app-read-config vault-core/policies/app-read-config.hcl
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/app/config username="app" password="changeme"
vault kv get -field=username secret/app/config        # prints: app

# 4. Continue with the full walkthrough:
#    vault-core/examples/basic/README.md
```

Then pick a use case from [use-cases/README.md](use-cases/README.md) (start with `C1.1` if you
are new to Vault).

## Tooling

All scripts use only the Node.js standard library (Node >= 20, no `npm install` needed) and exit
non-zero on failure. Run them from the repo root:

```bash
node tools/validate.mjs     # structure, documentation sections, policy HCL, verify.sh rules, secrets, Enterprise labels
node tools/check-links.mjs  # every relative Markdown link must resolve
node tools/secret-scan.mjs  # broader secret-shaped-literal and credential-file scan
```

- **`tools/validate.mjs`** — every topic folder has `README.md`, `policies/`, `config/`,
  `examples/basic/README.md`, `verify.sh`, `rotate-revoke.md`; topic READMEs (except
  `vault-core`) follow the fixed section order (what it is, when/when not to use it, how it
  works, prerequisites, walkthrough, verification, rotation and revocation, troubleshooting,
  security notes, related); Enterprise topic READMEs carry the **Vault Enterprise** label near
  the top; walkthroughs mention lease TTLs; use cases have the exact 9-section order plus
  `**Tier:**` and `Topic folder` metadata, every playbook is listed in `use-cases/README.md` and
  the tier-table counts match the folders; `rotate-revoke.md` has numbered rotate/revoke steps;
  policy files start with a `#` header comment and have balanced braces, no tabs, a
  `capabilities = [...]` per `path` block, only valid capabilities, comments directly above
  each path block, at most one trailing `*`; warns on `"*"`, unexplained `sudo`, unexplained
  `deny`, or an unconventional mount prefix; `verify.sh` has the standard shebang, `set -euo
  pipefail`, the `VAULT_ADDR` guard, `[OK]`/`[FAIL]` markers and the `SKIPPED: vault CLI not
  installed` line, and must stay read-only (no mutating `vault` commands, no secret reads);
  fails on leftover task markers and secret-shaped literals; fails when an Enterprise keyword
  appears outside an `enterprise/` folder or without the word `Enterprise` in the same file.
- **`tools/check-links.mjs`** — resolves every relative link in every `.md` file (external URLs are
  not used by the docs and are skipped).
- **`tools/secret-scan.mjs`** — broader scan: Vault token shapes (`hvs.`/`s.`/`b.`), private key
  blocks, literal password assignments, long base64-like blobs, `VAULT_TOKEN=<literal>`
  assignments, and committed `.env` / `*.tfstate` / `*.snap` files.
- **`.github/workflows/validate.yml`** — runs on every push and pull request:
  - `static-checks`: the three Node scripts, plus ShellCheck (`--severity=warning`) over every
    `.sh` script.
  - `vault-policy-fmt`: installs a pinned Vault CLI (version and SHA-256 checked) and runs
    `vault policy fmt` on temporary copies of every policy, failing on formatting differences.
  - `dev-smoke`: starts a throwaway **in-memory** `vault server -dev` (dev-only root token,
    placeholder values), runs the `vault-core` walkthrough commands, then `bash vault-core/verify.sh`.
    No real cluster, cloud API or credentials are involved.

## Conventions

- **Placeholders only.** `<VAULT_ADDR>`, `<ROOT_TOKEN>`, `<UNSEAL_KEY>`, `<DB_PASSWORD>`,
  `<CLIENT_SECRET>`, `changeme`, `$VAULT_TOKEN`. No file contains a real token, unseal share,
  recovery key, private key block or secret value.
- **Addresses and credentials in the shell**, never in files:
  `export VAULT_ADDR="<VAULT_ADDR>"` and `export VAULT_TOKEN="<ROOT_TOKEN>"` (or log in through
  an auth method). Local dev examples use `http://127.0.0.1:8200`.
- **Least privilege.** Policies grant only the capabilities a path needs; no `"*"` capability; no
  `sudo` without a comment explaining why Vault requires it; deny-by-default baseline.
- **Short-lived by default.** Dynamic and short-TTL credentials are preferred; every mount sets
  `default_lease_ttl` and `max_lease_ttl`; every role sets `token_ttl` and `token_max_ttl`.
- **OSS vs Enterprise.** Enterprise-only features are marked **Vault Enterprise** in the README
  and HCL comments of every file that uses them and live under `enterprise/` inside the relevant
  area. OSS topic folders never depend on Enterprise features.
- **Verify scripts are read-only** and never print secret values — only status, metadata, TTLs and
  `token lookup-self`.
- **Terraform snippets** use the `hashicorp/vault` provider and read `VAULT_ADDR`/`VAULT_TOKEN`
  from the environment; no hardcoded tokens.
- **Docs use relative links only**, no external images or badges.

## Verification and caveats

What is checked for this pack (locally and in CI on every push and pull request):

- **Static validation** — `tools/validate.mjs`, `tools/check-links.mjs` and
  `tools/secret-scan.mjs` run against the whole repository: structure, README and use-case
  section order, policy HCL rules, `verify.sh` boilerplate and read-only guarantees, relative
  links, secret-shaped literals, Enterprise keyword placement.
- **ShellCheck** — every `.sh` script (`verify.sh` files and helper scripts) is checked with
  `shellcheck --severity=warning`.
- **`vault policy fmt`** — CI installs a pinned Vault CLI (version and SHA-256 verified) and
  format-checks every policy file on temporary copies; it needs no Vault server or license.
- **Dev-server smoke test** — CI starts a throwaway **in-memory** `vault server -dev`
  (local development only, dev-only root token, placeholder values), runs the `vault-core`
  walkthrough commands (policies, KV v2 mount, token create/capabilities/renew/revoke) and
  then `bash vault-core/verify.sh` against it.
- **Official documentation** — version-sensitive commands and endpoints were verified against
  `developer.hashicorp.com/vault` documentation while authoring; minimum versions are stated in
  the affected READMEs.

What was **not** done:

- **No real or production Vault cluster was started or modified**, no `vault operator init`
  against a real cluster, no cloud API calls, no HSM/KMS calls, no Enterprise license used.
  The only Vault server ever started for this pack is the throwaway in-memory dev server in the
  CI smoke test. Commands are templates for you to run against your own throwaway or test
  environment.
- **No Kubernetes, Terraform, database or cloud resources were provisioned**; manifests and
  modules are configuration templates only.
- **No Enterprise feature was exercised** (DR failover, performance replicas, multi-tenant namespaces, HSM key wrapping,
  policy guardrails, the Enterprise engines). Those files are reviewed statically only.

Assumptions the reader should confirm for their own Vault version:

- CLI flags and API fields can change between minor releases; check the release notes of your
  Vault version. Minimum versions are called out where behaviour is version-sensitive (for
  example ACME support in PKI requires Vault 1.14+, `vault operator diagnose` a recent 1.15+
  CLI, secret-as-data Terraform provider ~> 4.x).
- Cloud auth and secrets engines depend on your cloud IAM setup, endpoints and regional quirks.
- HCP Vault cluster addresses, tiers and add-ons follow HashiCorp's managed-service current
  offerings.

## Repository counts

| Item | Count |
|---|---|
| Topic folders | 51 (vault-core 1, auth 12, secrets 13, integrations 9, operations 16) |
| Enterprise topic folders | 7 (2 secrets, 5 operations) |
| Policy files | 96 |
| `examples/basic` walkthroughs | 51 |
| Use cases | 59 (Common 20, Mid 20, Heavy 19 — of which 7 Enterprise) |

> The `validate.mjs` summary at the top of this repository's CI output is the authoritative count
> for policies, topics and examples.

## Documentation index

| Area | Topics |
|---|---|
| Core | [vault-core](vault-core/README.md) |
| Auth methods | [token](auth/token/README.md) · [approle](auth/approle/README.md) · [kubernetes](auth/kubernetes/README.md) · [jwt](auth/jwt/README.md) · [oidc](auth/oidc/README.md) · [ldap](auth/ldap/README.md) · [userpass](auth/userpass/README.md) · [cert](auth/cert/README.md) · [aws](auth/aws/README.md) · [gcp](auth/gcp/README.md) · [azure](auth/azure/README.md) · [github](auth/github/README.md) |
| Secrets engines | [kv](secrets/kv/README.md) · [pki](secrets/pki/README.md) · [transit](secrets/transit/README.md) · [database](secrets/database/README.md) · [aws](secrets/aws/README.md) · [azure](secrets/azure/README.md) · [gcp](secrets/gcp/README.md) · [ssh](secrets/ssh/README.md) · [totp](secrets/totp/README.md) · [identity](secrets/identity/README.md) · [ad](secrets/ad/README.md) |
| Integrations | [vault-agent](integrations/vault-agent/README.md) · [agent-injector](integrations/agent-injector/README.md) · [vault-secrets-operator](integrations/vault-secrets-operator/README.md) · [csi-provider](integrations/csi-provider/README.md) · [terraform](integrations/terraform/README.md) · [consul](integrations/consul/README.md) · [cicd](integrations/cicd/README.md) · [hcp-vault](integrations/hcp-vault/README.md) · [monitoring](integrations/monitoring/README.md) |
| Operations | [raft-ha](operations/raft-ha/README.md) · [auto-unseal](operations/auto-unseal/README.md) · [snapshot-restore](operations/snapshot-restore/README.md) · [rekey](operations/rekey/README.md) · [audit](operations/audit/README.md) · [telemetry](operations/telemetry/README.md) · [quotas](operations/quotas/README.md) · [upgrades](operations/upgrades/README.md) · [plugins](operations/plugins/README.md) · [hardening](operations/hardening/README.md) · [runbooks](operations/runbooks/README.md) |
| Operations — **Vault Enterprise** | [HSM key wrapping and rekey ceremony](operations/enterprise/seal-wrap/README.md) · [DR failover](operations/enterprise/dr-replication/README.md) · [performance replicas](operations/enterprise/performance-replication/README.md) · [multi-tenant isolation](operations/enterprise/namespaces/README.md) · [policy guardrails](operations/enterprise/sentinel/README.md) |
| Secrets — **Vault Enterprise** | [format-preserving encryption and tokenization](secrets/enterprise/transform/README.md) · [key management interoperability](secrets/enterprise/kmip/README.md) |
| Playbooks | [use-cases/README.md](use-cases/README.md) |
| Docs | [decision-matrix.md](docs/decision-matrix.md) · [cheatsheet.md](docs/cheatsheet.md) |
| Project | [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) · [CHANGELOG.md](CHANGELOG.md) · [LICENSE](LICENSE) |
| Tooling | [validate.mjs](tools/validate.mjs) · [check-links.mjs](tools/check-links.mjs) · [secret-scan.mjs](tools/secret-scan.mjs) · [validate.yml](.github/workflows/validate.yml) · [PR template](.github/PULL_REQUEST_TEMPLATE.md) |

## License

[MIT](LICENSE) © 2026 Andre Kurnia
