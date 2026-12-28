# Decision matrix — which Vault feature do I need?

Three lookup tables: picking an **auth method**, picking a **secrets engine**, and knowing what
is available in **Vault Community (OSS)** versus **Vault Enterprise**. Every row links to the
topic folder that holds the full walkthrough.

> Everything in this repository is placeholder-only and static. Commands are templates you run
> against a cluster *you* control; nothing here contacts a live Vault server.

## 1. Which auth method?

Ask: *what identity does the caller already have?* Prefer short-lived, platform-issued identity
over a stored secret.

| Caller / situation | Auth method | Why | Topic |
|---|---|---|---|
| CI/CD job with a platform-issued OIDC token (GitHub Actions, GitLab CI, and similar) | `jwt` or `oidc` | No stored secret; the token is bound to repository, branch and audience claims | [jwt](../auth/jwt/README.md), [oidc](../auth/oidc/README.md), [cicd](../integrations/cicd/README.md) |
| Pod in Kubernetes | `kubernetes` | Uses the pod's projected service-account token | [kubernetes](../auth/kubernetes/README.md) |
| VM or on-prem service with no platform identity | `approle` | Role ID plus short-lived, single-use SecretIDs; response-wrapping removes the stored secret | [approle](../auth/approle/README.md) |
| Workload on AWS / GCP / Azure | `aws` / `gcp` / `azure` | Cloud instance identity (IAM, metadata service, managed identity) replaces static credentials | [aws](../auth/aws/README.md), [gcp](../auth/gcp/README.md), [azure](../auth/azure/README.md) |
| Service holding a TLS client certificate (mTLS) | `cert` | Certificate chain trusted by Vault; no extra stored secret | [cert](../auth/cert/README.md) |
| Human with a corporate directory account | `ldap` | Directory groups map to policies; the password stays in the directory | [ldap](../auth/ldap/README.md) |
| Human with an SSO / OIDC identity provider | `oidc` | Browser login, MFA at the IdP, group claims map to policies | [oidc](../auth/oidc/README.md) |
| Local break-glass operator or initial bootstrap | `token` | Explicit root token only for setup and recovery; revoke or rotate after use | [token](../auth/token/README.md) |
| Small lab or legacy app that only supports username + password | `userpass` | Simple, but a stored password — avoid for production machines | [userpass](../auth/userpass/README.md) |
| GitHub-based login (legacy integration) | `github` | Only where OIDC is not possible; GitHub personal access tokens are long-lived | [github](../auth/github/README.md) |

Rule of thumb: machines use platform identity (`kubernetes`, `jwt`, `aws`, `gcp`, `azure`,
`cert`) or `approle`; humans use `oidc` or `ldap`; `token` is for bootstrap and break-glass only.

## 2. Which secrets engine?

Ask: *what kind of secret is it, and should Vault generate it?*

| Need | Engine | Lifetime / behaviour | Topic |
|---|---|---|---|
| Static configuration, versioned with rollback | `kv` (v2) | Long-lived, versioned, soft-delete | [kv](../secrets/kv/README.md) |
| Internal TLS certificates (root/intermediate CA, CRL, OCSP, ACME) | `pki` | Short-lived, auto-renewable | [pki](../secrets/pki/README.md) |
| Encrypt/decrypt data without the app holding keys | `transit` | Key material never leaves Vault | [transit](../secrets/transit/README.md) |
| Short-lived database credentials (PostgreSQL, MySQL, MSSQL) | `database` | Dynamic, TTL-bound | [database](../secrets/database/README.md) |
| Temporary AWS / GCP / Azure credentials | `aws` / `gcp` / `azure` | Dynamic, TTL-bound | [aws](../secrets/aws/README.md), [gcp](../secrets/gcp/README.md), [azure](../secrets/azure/README.md) |
| SSH access (one-time passwords or signed certificates) | `ssh` | Short-lived OTP or certificate | [ssh](../secrets/ssh/README.md) |
| Enroll and validate TOTP codes | `totp` | Per-user key | [totp](../secrets/totp/README.md) |
| Map identities across auth methods (entities, groups, aliases) | `identity` | Built-in system backend, not a mount | [identity](../secrets/identity/README.md) |
| Active Directory account checkouts | `ad` | Short-lived | [ad](../secrets/ad/README.md) |
| Replace sensitive data with non-sensitive tokens or keep its original format | Enterprise-only | Format-preserving encryption and tokenization | [format-preserving encryption and tokenization](../secrets/enterprise/transform/README.md) |
| Serve managed keys to external KMS-protocol clients | Enterprise-only | Key management interoperability | [KMS-protocol key management](../secrets/enterprise/kmip/README.md) |

## 3. Vault Community (OSS) vs Vault Enterprise

Everything here works on **Vault Community (OSS)** unless it lives under an `enterprise/`
folder and is labelled **Vault Enterprise**.

| Capability | Vault Community (OSS) | Vault Enterprise |
|---|---|---|
| HA cluster on Raft storage | Yes — [raft-ha](../operations/raft-ha/README.md) | Same |
| Auto-unseal with a cloud KMS | Yes — [auto-unseal](../operations/auto-unseal/README.md) | Same, plus HSM auto-unseal |
| Snapshots, restore, rekey, root-token rotation | Yes — [snapshot-restore](../operations/snapshot-restore/README.md), [rekey](../operations/rekey/README.md) | Same |
| Audit devices, telemetry, rate-limit quotas | Yes — [audit](../operations/audit/README.md), [telemetry](../operations/telemetry/README.md), [quotas](../operations/quotas/README.md) | Same |
| Disaster recovery across clusters | Take and restore snapshots manually | [disaster-recovery failover](../operations/enterprise/dr-replication/README.md) |
| Read scaling with secondary clusters | Single active HA cluster (standby nodes only) | [performance replicas](../operations/enterprise/performance-replication/README.md) |
| Multi-tenant isolation (per-tenant mounts, policies, quotas, audit) | Separate clusters or mounts per team | [multi-tenant isolation](../operations/enterprise/namespaces/README.md) |
| HSM-backed key wrapping and a formal rekey ceremony | Auto-unseal only; mounts are not wrapped by the HSM | [HSM key wrapping and rekey ceremony](../operations/enterprise/seal-wrap/README.md) |
| Policy-as-code guardrails on top of HCL policies | Policy HCL only (path-level capabilities) | [policy guardrails](../operations/enterprise/sentinel/README.md) |
| Format-preserving encryption and tokenization | Use `transit` for reversible encryption | [format-preserving encryption and tokenization](../secrets/enterprise/transform/README.md) |
| KMS-protocol key management for external clients | Not available | [KMS-protocol key management](../secrets/enterprise/kmip/README.md) |

## 4. How should the secret reach the application?

| Delivery path | Use it when | Topic |
|---|---|---|
| Vault Agent (auto-auth + templates + caching) | Apps on VMs or in containers that can read files and do not call Vault themselves | [vault-agent](../integrations/vault-agent/README.md) |
| Agent Injector | Kubernetes pods that should receive secrets as injected files or environment variables | [agent-injector](../integrations/agent-injector/README.md) |
| Vault Secrets Operator | Kubernetes-native sync from Vault paths into Kubernetes Secrets | [vault-secrets-operator](../integrations/vault-secrets-operator/README.md) |
| CSI provider | Kubernetes CSI volume mounts of secrets without the Agent | [csi-provider](../integrations/csi-provider/README.md) |
| Terraform provider | Managing Vault configuration (policies, mounts, roles) as code | [terraform](../integrations/terraform/README.md) |
| CI/CD OIDC (GitHub Actions, GitLab CI) | Short-lived credentials inside pipeline jobs | [cicd](../integrations/cicd/README.md) |

Next step: pick a playbook in [use-cases/README.md](../use-cases/README.md) (start with `C1.1`
if you are new to Vault) and keep [docs/cheatsheet.md](cheatsheet.md) open for the CLI basics.
