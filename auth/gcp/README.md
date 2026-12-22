# GCP auth method — Google Cloud service accounts and GCE instances logging in to Vault

`auth/gcp/` shows how Google Cloud workloads authenticate to Vault using their existing GCP
identity: an `iam`-type role accepts a service-account-signed JWT, a `gce`-type role accepts a GCE
instance identity token, and Vault returns a short-lived token bound to the role's policies and
TTLs.

- **Vault edition:** Vault Community Edition (OSS). Works on every edition.
- **Minimum Vault version:** Vault 1.15+ for the CLI shown (the `project` login parameter was
  removed in Vault 1.5.9+, 1.6.5+ and 1.7.2+; do not pass it).
- **Mount path used here:** `auth/gcp/` (the default).

## What it is

The GCP auth method exchanges a **Google Cloud identity proof** for a Vault token. There are two
role types:

| Role `type` | Who can log in | Proof presented at `auth/gcp/login` |
|---|---|---|
| `iam` | Any workload holding a service-account-signed JWT (on GCP or anywhere else) | JWT signed via `projects.serviceAccounts.signJwt` or a self-signed service-account JWT |
| `gce` | Only a GCE instance (or a workload on it) | Instance identity metadata token from the GCE metadata server |

| Concept | One-line meaning |
|---|---|
| `bound_service_accounts` | For `iam` (required) and optionally `gce`: list of service-account emails or IDs allowed to log in. Avoid `*`. |
| `max_jwt_exp` | `iam`-only: maximum accepted JWT lifetime (default `15m`). Longer JWTs are rejected. |
| `bound_projects`, `bound_zones`, `bound_regions`, `bound_labels` | `gce`-only constraints on where the instance runs and how it is labelled. |
| `auth/gcp/config` `credentials` | JSON of a GCP service account Vault uses to call Google APIs; leave empty to use Application Default Credentials on GCE/GKE. |

## When to use it / When NOT to use it

### When to use it

- **GCP workloads** (GCE, GKE with Workload Identity, Cloud Run jobs, on-prem services holding a
  service-account key) that need Vault tokens without a static Vault secret.
- **`iam` roles for portability:** a service account can sign a JWT from anywhere, so the same
  role works on GCP and outside it.
- **`gce` roles when you want infrastructure constraints** (project, zone/region, instance group,
  labels) in addition to the instance's service account.

### When NOT to use it

- **Non-GCP workloads.** Use [Kubernetes](../kubernetes/README.md), [JWT](../jwt/README.md),
  [AWS](../aws/README.md), [Azure](../azure/README.md) or [AppRole](../approle/README.md).
- **Humans.** Use [OIDC](../oidc/README.md) or [LDAP](../ldap/README.md).
- **`bound_service_accounts="*"` or wildcard roles.** That accepts any service account that can
  sign a JWT; bind exact accounts.
- **When Vault cannot reach Google APIs.** JWT verification and `gce` metadata checks require
  outbound access (or `custom_endpoint` overrides for private environments).

## How it works

```
   GCP workload                                       Google APIs
   (service account / GCE instance)                    ▲  verify JWT signature / token
        │ 1. sign JWT via projects.serviceAccounts.signJwt (iam role)   │
        │    or read instance identity metadata token   (gce role)      │
        │ 2. POST /v1/auth/gcp/login { role, jwt }                       │
        ▼                                                                │
 ┌───────────────────────────────────────────────────────────────┐     │
 │ Vault · gcp/ auth mount                                        │─────┘
 │   config: credentials=@<GCP_CREDS_FILE> (or ADC on GCE)       │
 │   role dev-role: type=iam                                     │
 │     bound_service_accounts=[<GCP_SA_EMAIL>]                   │
 │     max_jwt_exp=15m                                           │
 │     token_policies=[default, gcp-login], ttl=1h, max_ttl=4h   │
 └───────────────────────────────────────────────────────────────┘
        │ 3. JWT valid, service account matches, exp ≤ max_jwt_exp → mint token
        ▼
   Vault token: policies=[default, gcp-login], ttl=1h, max_ttl=4h
```

**`iam` type in detail:** the client obtains a JWT whose subject is the service account — either
by calling the IAM Credentials API `projects.serviceAccounts.signJwt` with its credentials, or
with a self-signed service-account JWT. Vault fetches the service account's public keys from
Google, verifies the signature, checks the `exp` claim against the role's `max_jwt_exp`, and
matches the service account (email or unique ID) against `bound_service_accounts`. The Vault CLI
helper does all of this for you (`vault login -method=gcp role=... service_account=...`).

**`gce` type in detail:** the client must be running on a GCE instance and reads an instance
identity metadata token. Vault validates it with Google and then checks the role's GCE
constraints: `bound_projects`, `bound_zones` / `bound_regions`, `bound_instance_groups`, and
`bound_labels` (`key:value` pairs), plus `bound_service_accounts` when set. It cannot be used from
outside GCE.

**Vault's own credentials:** to verify logins Vault calls Google APIs. On GCE/GKE it can use
Application Default Credentials from the instance's service account (leave `credentials` unset).
Elsewhere, configure a service account's JSON key with `vault write auth/gcp/config
credentials=@<GCP_CREDS_FILE>`.

## Prerequisites

- **Edition:** OSS or Enterprise; no license needed.
- **Version:** Vault 1.15+ for the CLI shown; `project` login parameter removed (Vault 1.5.9+,
  1.6.5+, 1.7.2+).
- **For the operator setup steps:** only a Vault you control (the in-memory dev server is enough —
  **in-memory, local development only**).
- **For an actual login:**
  - A GCP service account you own and either its JSON key file (outside GCP) or a GCE instance /
    GKE node running as that service account.
  - Network access from Vault to Google APIs (or `custom_endpoint` overrides for Private Google
    Access environments).
  - Optionally a service-account JSON key for Vault itself when Vault is not running on GCP with
    ADC; the service account needs permission to read IAM/service-account data used in
    verification (and key create/delete if you want `rotate-root`).
- **Tools:** `vault`, `jq` optional.

## Step-by-step walkthrough

The full runnable operator sequence is in [`examples/basic/README.md`](examples/basic/README.md).
Summary:

```bash
export VAULT_ADDR="<VAULT_ADDR>"       # local dev: http://127.0.0.1:8200
export VAULT_TOKEN="<ROOT_TOKEN>"      # operator token

# 1. Least-privilege policies
vault policy write gcp-login policies/gcp-login.hcl   # what workloads receive after login
vault policy write gcp-admin policies/gcp-admin.hcl   # operator: roles and mount config

# 2. Enable and tune the mount (explicit TTL ceiling)
vault auth enable gcp
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h gcp/

# 3. Only when Vault is NOT on GCP with ADC: give it a service-account key to call Google APIs
vault write auth/gcp/config credentials=@<GCP_CREDS_FILE>

# 4. Create an IAM role bound to one service account, with explicit TTLs
vault write auth/gcp/role/dev-role \
  type=iam \
  bound_service_accounts="<GCP_SA_EMAIL>" \
  token_policies="gcp-login" \
  token_ttl=1h \
  token_max_ttl=4h \
  max_jwt_exp=15m

# 5. Log in with the bound service account (outside GCP: sign a JWT via the credentials file)
vault login -method=gcp \
  role="dev-role" \
  service_account="<GCP_SA_EMAIL>" \
  jwt_exp="15m" \
  credentials=@<GCP_CREDS_FILE>

# Inside GCP (GCE VM or GKE node running as the service account) the helper needs no files:
# vault login -method=gcp role="dev-role"
```

A `gce`-type role adds infrastructure constraints instead:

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

Raw login once you already hold a JWT: `vault write -field=token auth/gcp/login role="dev-role"
jwt="<SIGNED_JWT>"`. Run `vault auth help gcp` for every CLI helper option.

Files in this folder:

| File | Purpose |
|---|---|
| [`policies/gcp-login.hcl`](policies/gcp-login.hcl) | Login policy for workloads (`auth/gcp/login` create + update) |
| [`policies/gcp-admin.hcl`](policies/gcp-admin.hcl) | Operator: roles, mount config, rotate-root |
| [`config/role-dev.json`](config/role-dev.json) | `POST /v1/auth/gcp/role/dev-role` payload shape for `type=iam` |
| [`config/role-gce.json`](config/role-gce.json) | Same for a `type=gce` role with project/zone/label constraints |

## Verification

With an operator token after the walkthrough:

```bash
vault read sys/auth/gcp/tune
# default_lease_ttl 1h, max_lease_ttl 4h

vault list auth/gcp/roles
# Keys
# ----
# dev-role

vault read auth/gcp/role/dev-role
# type iam, bound_service_accounts [<GCP_SA_EMAIL>], max_jwt_exp 15m,
# token_policies, token_ttl, token_max_ttl

vault read -format=json auth/gcp/config | grep -E '"(iam_alias|gce_alias)"'
# credentials are never returned
```

Run the scripted checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

Expected output shape: `[OK] policy gcp-login exists`, `[OK] policy gcp-admin exists`,
`[OK] auth/gcp/ mount present`, a config line (`[OK] auth/gcp/config readable` or `[SKIP]` when the
optional config was not written), `[OK] gcp role dev-role exists`, plus tune, role metadata,
current-token and capability lines, and `All auth/gcp checks completed.` Missing policies, mount or
role print `[FAIL]` and exit non-zero.

## Rotation and revocation

- **Vault's stored key:** `vault write -f auth/gcp/config/rotate-root` replaces the service-account
  key in `auth/gcp/config` with a new Vault-generated key (only meaningful when `credentials` were
  configured directly; the service account needs key create/delete permission).
- **Bound service account:** `vault write auth/gcp/role/dev-role/service-accounts add="<NEW_SA>"
  remove="<OLD_SA>"` or rewrite the role with the new `bound_service_accounts`.
- **Tokens:** `vault token revoke -accessor "<ACCESSOR>"` or
  `vault token revoke -prefix "auth/gcp/login"` for every token the mount issued.
- **Full removal:** delete roles, disable the mount (`vault auth disable gcp/`, which also removes
  the stored config), delete the policies.

Full commands: [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Login error: `Expiration date must be set to no more than 15 mins` / `role requires that service account JWTs expire within ...` | The JWT's `exp` is further out than the role's `max_jwt_exp` (default `15m`) | Request a shorter `jwt_exp="15m"` or raise `max_jwt_exp` on the role |
| Login fails with `permission denied` | The signing service account does not match `bound_service_accounts`, or `type` is wrong (JWT sent to a `gce` role or vice versa) | Compare the service account email/ID with `vault read auth/gcp/role/<role>` |
| `iam` login fails on an outside-GCP machine | No credentials were supplied to the CLI helper, or the key lacks `iam.serviceAccounts.signJwt` | Pass `service_account=` and `credentials=@<GCP_CREDS_FILE>`; `vault auth help gcp` shows the full option list |
| `gce` login fails from a workstation | `gce` roles only accept GCE instance identity tokens | Use an `iam` role outside GCE |
| `gce` login rejected although on GCE | Project, zone/region, instance group or label constraint not satisfied | Read the role's `bound_*` values and align the instance or the role |
| Vault error fetching Google public keys / credentials | Vault is not on GCP with ADC and has no `credentials` configured, or cannot reach Google APIs | Run `vault write auth/gcp/config credentials=@<GCP_CREDS_FILE>`, check egress, or set `custom_endpoint` |
| `unexpected response code 404` from a login attempting to pass `project=` | The `project` login parameter was removed | Remove `project=`; the service-account email or instance metadata tells Vault the project |

## Security notes

- **Bind exact service accounts.** `bound_service_accounts` is the access decision for `iam`
  roles; never use `*`. Prefer emails or numeric unique IDs of the specific accounts.
- **Keep `max_jwt_exp` short.** The default 15 minutes keeps the signed login assertion short-lived;
  raise it only as far as your signing path requires.
- **Prefer `iam` with short-lived credentials** (Workload Identity, GKE metadata) over downloaded
  service-account keys. Keys are long-lived secrets; if you must use one, rotate it regularly.
- **`gce` roles add location constraints:** project, zone/region, instance group and labels narrow
  which instances qualify even if they share a service account.
- **Vault's own credentials:** leave `credentials` unset on GCE/GKE to use ADC; elsewhere store a
  dedicated service account with least privilege and rotate it with
  `vault write -f auth/gcp/config/rotate-root`. Reading the config never returns the key.
- **Short TTLs:** mount 1h/4h ceiling; role `token_ttl=1h`, `token_max_ttl=4h`.
- **Least privilege:** workloads receive only `default` + `gcp-login`; `gcp-admin` is for operators.
- **Audit and hardening:** see [`operations/audit/README.md`](../../operations/audit/README.md) and
  [`operations/hardening/README.md`](../../operations/hardening/README.md).

## Related

- Use cases: [C1.14 — lease, renew and revoke basics](../../use-cases/common/C1.14-lease-renew-revoke-basics.md),
  [C1.15 — token and policy troubleshooting](../../use-cases/common/C1.15-token-policy-troubleshooting.md),
  [C1.3 — Kubernetes auth with a service account](../../use-cases/common/C1.3-kubernetes-auth-service-account.md).
- Sibling auth methods: [aws](../aws/README.md), [azure](../azure/README.md),
  [kubernetes](../kubernetes/README.md), [jwt](../jwt/README.md), [approle](../approle/README.md),
  [cert](../cert/README.md), [oidc](../oidc/README.md), [ldap](../ldap/README.md),
  [userpass](../userpass/README.md), [github](../github/README.md).
- Related topics: [secrets/gcp](../../secrets/gcp/README.md) (dynamic GCP credentials issued by
  Vault), [secrets/identity](../../secrets/identity/README.md), [vault-core](../../vault-core/README.md),
  [integrations/vault-agent](../../integrations/vault-agent/README.md).
