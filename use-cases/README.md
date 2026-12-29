# use-cases — tiered Vault playbooks (Common · Mid · Heavy)

Each file in this folder is a self-contained playbook: goal, architecture diagram, prerequisites,
least-privilege policies, ordered commands, verification, rotation/revocation and the reasoning
behind the design. Every playbook links back to the matching topic folder for deeper reference.

```
use-cases/
  common/                 # first day with Vault — single capability end-to-end (Vault OSS)
  mid/                    # engineers wiring real workloads (Vault OSS; M1.17 HCP Vault)
  heavy/                  # platform / security engineering (Vault OSS)
  heavy/enterprise/       # **Vault Enterprise** playbooks only
```

## Tier table

| Tier | Folder | Audience | Scope | Playbooks |
|---|---|---|---|---|
| **Common** | `common/` | First day with Vault | One capability end-to-end; dev server is usually enough | 20 |
| **Mid** | `mid/` | Engineers wiring real workloads | Integrations, policy architecture, lifecycle automation | 20 |
| **Heavy** | `heavy/` | Platform / security engineering | HA clusters, CI gates, incident response, hardening (12 OSS + 7 Enterprise under `heavy/enterprise/`) | 19 |

## How to run a use case

1. Read the **Prerequisites** section: note the edition (OSS vs **Vault Enterprise**), minimum
   Vault version, and whether a local dev server, a small Raft test cluster, a Kubernetes cluster
   or a Terraform install is required.
2. Export placeholders in your own shell — never paste real credentials into files:
   ```bash
   export VAULT_ADDR="<VAULT_ADDR>"
   export VAULT_TOKEN="<ROOT_TOKEN>"
   ```
3. Run the **Steps** in order against a throwaway test cluster (or `vault server -dev`, which is
   **in-memory, local development only**). Anything that touches cloud KMS, Kubernetes or a
   database needs that external system available as a test instance.
4. Run the **Verify** commands. Expected output is described as a shape — never paste real secret
   values into tickets or chat.
5. When finished, run the **Rotate / Revoke / Destroy** section to remove everything the playbook
   created (leases, tokens, roles, mounts, policies).

## Index — Common tier (`common/`, Vault OSS)

| ID | Focus | Area | Edition |
|---|---|---|---|
| [C1.1](common/C1.1-kv-v2-versioned-secrets-cas.md) | KV v2 versioned secrets with compare-and-swap | secrets/kv | OSS |
| [C1.2](common/C1.2-approle-wrapped-secret-id.md) | AppRole login for one service with a response-wrapped SecretID | auth/approle | OSS |
| [C1.3](common/C1.3-kubernetes-auth-service-account.md) | Kubernetes auth for one service account | auth/kubernetes | OSS |
| [C1.4](common/C1.4-oidc-human-login-readonly.md) | Human login through OIDC with a read-only policy | auth/oidc | OSS |
| [C1.5](common/C1.5-dynamic-postgresql-credentials.md) | Dynamic PostgreSQL credentials with leases | secrets/database | OSS |
| [C1.6](common/C1.6-internal-pki-intermediate-and-leaf.md) | Internal PKI: intermediate CA and leaf certificate issuance | secrets/pki | OSS |
| [C1.7](common/C1.7-transit-encrypt-decrypt.md) | Transit encrypt/decrypt with a named key | secrets/transit | OSS |
| [C1.8](common/C1.8-dynamic-aws-credentials.md) | Dynamic AWS credentials from an assumed IAM role | secrets/aws | OSS |
| [C1.9](common/C1.9-ssh-otp-host-login.md) | SSH OTP login for one host | secrets/ssh | OSS |
| [C1.10](common/C1.10-totp-enrollment.md) | TOTP key enrollment, code generation and validation | secrets/totp | OSS |
| [C1.11](common/C1.11-audit-devices-file-and-second.md) | Audit devices: file plus a second device | operations/audit | OSS |
| [C1.12](common/C1.12-raft-snapshot-and-restore.md) | Snapshot a Raft cluster and restore it | operations/snapshot-restore | OSS |
| [C1.13](common/C1.13-rotate-root-token.md) | Rotate the root token safely | operations/rekey | OSS |
| [C1.14](common/C1.14-lease-renew-revoke-basics.md) | Lease renewal and revocation basics | vault-core | OSS |
| [C1.15](common/C1.15-token-policy-troubleshooting.md) | Token and policy troubleshooting | vault-core | OSS |
| [C1.16](common/C1.16-userpass-self-service-password.md) | Userpass login with self-service password change | auth/userpass | OSS |
| [C1.17](common/C1.17-ssh-signed-certificates.md) | SSH signed user certificates from a Vault host CA | secrets/ssh | OSS |
| [C1.18](common/C1.18-cert-auth-mtls-service.md) | TLS certificate auth for a service over mTLS | auth/cert | OSS |
| [C1.19](common/C1.19-identity-entities-groups.md) | Identity entities, internal groups and aliases for shared policies | secrets/identity | OSS |
| [C1.20](common/C1.20-transit-datakey-envelope.md) | Envelope encryption with Transit datakey | secrets/transit | OSS |

## Index — Mid tier (`mid/`, Vault OSS unless noted)

| ID | Focus | Area | Edition |
|---|---|---|---|
| [M1.1](mid/M1.1-vault-agent-auto-auth-templates.md) | Vault Agent: auto-auth, template rendering, caching | integrations/vault-agent | OSS |
| [M1.2](mid/M1.2-agent-injector-annotations.md) | Agent Injector annotations per Deployment | integrations/agent-injector | OSS |
| [M1.3](mid/M1.3-vso-sync-kv-pki-dynamic.md) | Vault Secrets Operator syncing KV, PKI and dynamic secrets | integrations/vault-secrets-operator | OSS |
| [M1.4](mid/M1.4-csi-provider-volume-mounts.md) | CSI provider mounting secrets as volumes | integrations/csi-provider | OSS |
| [M1.5](mid/M1.5-terraform-provider-secrets-at-apply.md) | Terraform provider reading secrets at apply time | integrations/terraform | OSS |
| [M1.6](mid/M1.6-github-actions-oidc-aws-creds.md) | GitHub Actions OIDC → JWT auth → short-lived AWS credentials | integrations/cicd | OSS |
| [M1.7](mid/M1.7-gitlab-ci-oidc-db-creds.md) | GitLab CI OIDC → JWT auth → dynamic database credentials | integrations/cicd | OSS |
| [M1.8](mid/M1.8-policy-architecture-templated.md) | Policy architecture: topic-based plus templated policies | vault-core | OSS |
| [M1.9](mid/M1.9-auth-migration-userpass-to-oidc.md) | Auth migration from userpass to OIDC without downtime | auth/oidc | OSS |
| [M1.10](mid/M1.10-pki-lifecycle-crl-ocsp-acme.md) | PKI lifecycle: intermediate rotation, CRL/OCSP, ACME | secrets/pki | OSS |
| [M1.11](mid/M1.11-automated-rotation-static-roles-kv.md) | Automated rotation of database static roles and KV values | secrets/database | OSS |
| [M1.12](mid/M1.12-agent-approle-response-wrapping.md) | Vault Agent + AppRole with response-wrapped SecretIDs | integrations/vault-agent | OSS |
| [M1.13](mid/M1.13-auto-unseal-cloud-kms.md) | Auto-unseal with a cloud KMS | operations/auto-unseal | OSS |
| [M1.14](mid/M1.14-prometheus-grafana-telemetry.md) | Prometheus telemetry and Grafana dashboard | integrations/monitoring | OSS |
| [M1.15](mid/M1.15-audit-siem-pipeline.md) | Shipping audit logs to a SIEM | operations/audit | OSS |
| [M1.16](mid/M1.16-quotas-rate-limits-per-path.md) | Rate-limit quotas per path | operations/quotas | OSS |
| [M1.17](mid/M1.17-hcp-vault-dedicated-basics.md) | HCP Vault Dedicated: connect, store KV, monitor | integrations/hcp-vault | **Vault Enterprise** (managed) |
| [M1.18](mid/M1.18-ldap-login-group-mapping.md) | LDAP login with group-based policy mapping | auth/ldap | OSS |
| [M1.19](mid/M1.19-ad-secrets-engine-service-accounts.md) | Active Directory service accounts with check-out/check-in libraries | secrets/ad | OSS |
| [M1.20](mid/M1.20-rekey-unseal-keys-automation.md) | Unseal key rekey and root token rotation with verification | operations/rekey | OSS |

## Index — Heavy tier (`heavy/` OSS + `heavy/enterprise/` **Vault Enterprise**)

| ID | Focus | Area | Edition |
|---|---|---|---|
| [H1.1](heavy/H1.1-raft-ha-production-cluster.md) | Production integrated-storage HA cluster (3–5 nodes, TLS, autopilot) | operations/raft-ha | OSS |
| [H1.2](heavy/H1.2-backup-restore-dr-drill.md) | Backup, restore and disaster-recovery drill runbook | operations/snapshot-restore | OSS |
| [H1.3](heavy/H1.3-policy-as-code-ci.md) | Policy-as-code testing and CI gates | vault-core | OSS |
| [H1.4](heavy/H1.4-tamper-evident-audit-pipeline.md) | Tamper-evident audit pipeline | operations/audit | OSS |
| [H1.5](heavy/H1.5-hardening-checklist-as-code.md) | Hardening checklist as code | operations/hardening | OSS |
| [H1.6](heavy/H1.6-zero-trust-k8s-multi-cluster.md) | Zero-trust secret delivery across Kubernetes clusters (VSO + CSI + Agent) | integrations/vault-secrets-operator | OSS |
| [H1.7](heavy/H1.7-upgrade-compatibility-runbook.md) | Upgrade and compatibility runbook | operations/upgrades | OSS |
| [H1.8](heavy/H1.8-plugin-management.md) | Plugin registration, version pinning and upgrades | operations/plugins | OSS |
| [H1.9](heavy/H1.9-incident-runbooks.md) | Incident runbooks (seal, node loss, corruption, lost keys, token compromise) | operations/runbooks | OSS |
| [H1.10](heavy/enterprise/H1.10-dr-failover.md) | DR failover between Enterprise clusters | operations/enterprise/ — DR failover | **Vault Enterprise** |
| [H1.11](heavy/enterprise/H1.11-performance-replicas.md) | Performance replicas and read scaling | operations/enterprise/ — performance replicas | **Vault Enterprise** |
| [H1.12](heavy/enterprise/H1.12-multi-tenant-isolation.md) | Multi-tenant isolation with per-tenant policies, quotas and audit | operations/enterprise/ — multi-tenant isolation | **Vault Enterprise** |
| [H1.13](heavy/enterprise/H1.13-hsm-key-wrapping-rekey.md) | HSM auto-unseal, HSM-backed key wrapping and rekey ceremony | operations/enterprise/ — HSM key wrapping | **Vault Enterprise** |
| [H1.14](heavy/enterprise/H1.14-policy-guardrails.md) | Policy guardrails with EGP/RGP rules | operations/enterprise/ — policy guardrails | **Vault Enterprise** |
| [H1.15](heavy/H1.15-seal-migration-shamir-to-auto-unseal.md) | Seal migration from Shamir unseal keys to cloud KMS auto-unseal | operations/auto-unseal | OSS |
| [H1.16](heavy/H1.16-vault-consul-storage-ha.md) | Vault HA with Consul storage: ACLs, service registration and snapshot routine | integrations/consul | OSS |
| [H1.17](heavy/H1.17-file-to-raft-storage-migration.md) | Storage migration from the file backend to integrated storage (Raft) | operations/raft-ha | OSS |
| [H1.18](heavy/enterprise/H1.18-transform-tokenization-fpe-pci.md) | Format-preserving encryption and tokenization for PCI cardholder data | secrets/enterprise/ — data protection (FPE and tokenization) | **Vault Enterprise** |
| [H1.19](heavy/enterprise/H1.19-kmip-key-service-database-tde.md) | Key management interoperability service for database transparent data encryption (TDE) | secrets/enterprise/ — key management interoperability | **Vault Enterprise** |

## Area coverage map

| Area | Common | Mid | Heavy |
|---|---|---|---|
| `vault-core/` | C1.14, C1.15 | M1.8 | H1.3 |
| `auth/` | C1.2, C1.3, C1.4, C1.16, C1.18 | M1.9, M1.18 | — |
| `secrets/` | C1.1, C1.5, C1.6, C1.7, C1.8, C1.9, C1.10, C1.19, C1.20 | M1.10, M1.11, M1.19 | H1.18, H1.19 (**Vault Enterprise**) |
| `integrations/` | — | M1.1, M1.2, M1.3, M1.4, M1.5, M1.6, M1.7, M1.12, M1.14, M1.17 | H1.6, H1.16 |
| `operations/` | C1.11, C1.12, C1.13 | M1.13, M1.15, M1.16, M1.20 | H1.1, H1.2, H1.4, H1.5, H1.7, H1.8, H1.9, H1.10, H1.11, H1.12, H1.13, H1.14, H1.15, H1.17 |

## Conventions

- **IDs**: `C1.x` Common, `M1.x` Mid, `H1.x` Heavy; file names are `<ID>-<slug>.md`.
- **Section order** in every playbook: Goal → Architecture → Prerequisites → Policies → Steps →
  Verify → Rotate / Revoke / Destroy → Read it → Pitfalls & production hardening.
- **Placeholders**: `<VAULT_ADDR>`, `<ROOT_TOKEN>`, `<DB_PASSWORD>`, `$VAULT_TOKEN`, `changeme`.
  Never commit real tokens, unseal keys, private keys or snapshots.
- **Enterprise playbooks** live only under `heavy/enterprise/` and carry the **Vault Enterprise**
  label in their metadata line; every Enterprise-only feature is marked the same way wherever it
  appears.
- **No live infrastructure**: every command is a template for a cluster *you* run. Commands were
  checked statically (structure, policy HCL, links, secret shapes) and against official HashiCorp
  documentation where noted — they were not executed against a live Vault cluster from this repo.
- **Relative links only**, no external images or badges.
