# vault-core — Vault architecture, tokens, leases, policies and configuration

`vault-core/` is the foundation every other folder builds on. Read it first if you are new to
HashiCorp Vault: it explains the mental model (storage, barrier, seal, token store, lease
hierarchy), the policy language, `vault.hcl` anatomy, the dev-vs-production split and the
failure modes that bite people first.

- **Vault edition:** Vault Community Edition (OSS). Enterprise-only capabilities are listed in
  [Enterprise notes](#enterprise-notes) and linked to `operations/enterprise/`.
- **Minimum version:** Vault 1.15+ for the CLI flags shown (most commands work on 1.10+).

## 1. What Vault is (the 60-second model)

```
        client (CLI / API / Agent)
                  │  HTTPS :8200  (TLS listener)
                  ▼
        ┌───────────────────┐
        │   Vault server    │
        │  ┌─────────────┐  │
        │  │ auth methods│──┼──► token (identity + policies + TTL)
        │  ├─────────────┤  │
        │  │ secrets     │  │   each request is: authenticate → authorize
        │  │ engines     │  │   (policy check) → audit → route to backend
        │  ├─────────────┤  │
        │  │ system      │  │
        │  └─────────────┘  │
        │  ┌─────────────┐  │
        │  │ barrier     │  │   authenticated encryption of everything below
        │  ├─────────────┤  │
        │  │ seal        │  │   unseal keys (Shamir) or auto-unseal KMS
        │  └─────────────┘  │
        └─────────┬─────────┘
                  ▼
           storage backend (integrated Raft, Consul, …) — encrypted blobs only
```

| Concept | One-line meaning |
|---|---|
| **Storage backend** | Durable store (integrated Raft in production) holding only ciphertext. |
| **Barrier** | Authenticated encryption layer; all data written below it is encrypted with the root key. |
| **Seal / unseal** | The barrier is sealed until the root key is reconstructed from unseal shares (Shamir) or unwrapped from a KMS key (auto-unseal). Sealed Vault forwards nothing. |
| **Token store** | Every Vault request is tied to a token. Tokens carry policies, a TTL, a max TTL and are leases themselves. |
| **Auth method** | Exchanges an external identity (Kubernetes service account, OIDC user, AppRole SecretID…) for a Vault token. |
| **Secrets engine** | A mounted backend that stores or generates data at a path (`secret/`, `database/`, `pki/`, `transit/`…). |
| **Lease** | Every dynamic secret and every token is issued with a lease: `lease_id`, `ttl`, `renewable`. Revoke the lease to revoke the credential. |
| **Audit device** | Every request and response is hashed and written to one or more audit backends. |

## 2. When to use this folder

- You need the conceptual model before enabling an auth method or engine.
- You are writing a token policy and want a commented, least-privilege reference.
- You are debugging `permission denied`, `lease not found`, `token is expired` or seal issues.
- You are learning the CLI/API shape and want a safe dev-server walkthrough.

**When NOT to use it:** for production cluster layout, TLS and storage design go to
[`operations/raft-ha/`](../operations/raft-ha/README.md); for workload secret delivery go to
[`integrations/`](../integrations/); for end-to-end scenarios go to [`use-cases/`](../use-cases/README.md).

## 3. Token model and lease hierarchy

```
root token (or operator with sudo paths)
  └── service token "deployer" (policies: app-deployer, ttl 1h, max_ttl 4h)
        ├── child token issued by `vault token create` (ttl ≤ parent remaining TTL, unless orphan)
        └── auth-method token (AppRole / Kubernetes / OIDC …)
              └── leased secret: database/creds/app  → lease_id "database/creds/app/<id>"
                    └── lease renewal bounded by token max TTL and role max_ttl
```

- **Root token**: full access, never used for day-to-day work. Create it only to bootstrap
  (or via [`operations/rekey/`](../operations/rekey/README.md)) and revoke it when done.
- **Service tokens**: the normal token. Default is *renewable* until `max_ttl`; revoke with
  `vault token revoke <token-or-accessor>`.
- **Batch tokens**: lightweight, not persisted in storage, **not renewable**, cannot create
  child tokens. Request them with `vault token create -type=batch -policy=… -ttl=…`.
- **Periodic tokens**: service tokens whose TTL resets on renewal; require `sudo` on `auth/token/create` and
  should be rare.
- **Token accessor**: stable handle used to look up or revoke a token without knowing its value.
- **Lease hierarchy**: revoking a token revokes its child tokens and the leases it created
  (tokens created with `-orphan` are outside that tree).

Lease lifecycle commands:

```bash
vault lease lookup "<LEASE_ID>"                 # shows issue_time, expire_time, ttl, renewable
vault lease renew "<LEASE_ID>"                  # extend up to the role's max_ttl
vault lease revoke "<LEASE_ID>"                 # revoke one lease
vault lease revoke -prefix database/creds/app   # revoke every lease under a prefix
vault lease renew -increment=30m "<LEASE_ID>"   # request a specific increment (capped)
```

## 4. Policy language in one screen

Policies are deny-by-default. A token gets the union of its policies, and an explicit `deny`
overrides any `read`/`update` grant in another attached policy.

```hcl
# KV v2 data path: read the current version of one secret.
path "secret/data/app/config" {
  capabilities = ["read"]
}

# KV v2 metadata: list key names under app/ (no values are returned).
path "secret/metadata/app" {
  capabilities = ["list"]
}
```

| Capability | Meaning |
|---|---|
| `create` | Create a new entry (POST that must create something new). |
| `read` | GET. |
| `update` | POST/PUT that modifies an existing entry (many writes are create+update). |
| `patch` | Partial update on engines that support it (KV v2). |
| `delete` | DELETE an entry. |
| `list` | LIST, returns key names only. |
| `sudo` | Bypass the root-protected check on `sys/` and `auth/token/create` paths that require it. |
| `deny` | Explicit deny; overrides grants from other policies. |

Rules used across this library:

- One trailing `*` wildcard on a leaf path at most (`secret/data/app/*`), never a `"*"` capability.
- Policies are attached only to tokens that need them; prefer one policy per workload.
- Every path block is preceded by a comment explaining its purpose (the validator warns otherwise).

Reference policies in this folder:

- [`policies/app-read-config.hcl`](policies/app-read-config.hcl) — read-only KV v2 consumer.
- [`policies/lease-admin.hcl`](policies/lease-admin.hcl) — operator lease lookup/renew/revoke.

## 5. `vault.hcl` anatomy

Full annotated shape (also in [`config/vault-anatomy.hcl`](config/vault-anatomy.hcl)):

```hcl
# Storage: integrated Raft for production (single-node or HA). Dev walkthroughs may use "inmem".
storage "raft" {
  path    = "/vault/data"
  node_id = "vault-1"
}

# Optional: auto-unseal instead of Shamir shares (cloud KMS). See operations/auto-unseal/.
# seal "awskms" { region = "us-east-1" kms_key_id = "<KMS_KEY_ID>" }

# Listener: one block per bind address. TLS is required outside localhost.
listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "/etc/vault/tls/vault.crt"
  tls_key_file  = "/etc/vault/tls/vault.key"
  tls_min_version = "tls12"
}

api_addr     = "https://vault-1.example.com:8200"      # advertised to clients / forwarders
cluster_addr = "https://vault-1.example.com:8201"      # node-to-node cluster traffic
disable_mlock = false                                   # keep true in containers without IPC_LOCK
ui            = true
```

| Stanza / key | Purpose | Notes |
|---|---|---|
| `storage` | Durable backend | Exactly one. `raft` for production; `inmem` only for local dev. |
| `listener "tcp"` | Client + cluster listener | `tls_disable = true` only on loopback. |
| `seal` | Auto-unseal (optional) | Cloud KMS / HSM-backed; removes manual unseal. |
| `api_addr` | Address clients use to reach this node | Required for HA forwarding and plugins. |
| `cluster_addr` | Address peers use for cluster traffic | Required for HA. |
| `disable_mlock` | Disables `mlock(2)` of memory | `true` only when the OS/container cannot lock memory. |
| `telemetry` | Metrics sink | See [`integrations/monitoring/`](../integrations/monitoring/README.md). |
| `audit` | Optional inline audit device | Prefer `vault audit enable` so it is managed in storage. |

## 6. Dev vs production

| | `vault server -dev` | Production |
|---|---|---|
| Storage | in-memory | integrated Raft (HA) or Consul |
| Seal | auto-unsealed, root token printed | Shamir shares or auto-unseal |
| TLS | disabled, loopback | mandatory, `tls12` minimum |
| Audit | none | ≥ 2 audit devices before go-live |
| Use for | local examples in this repo | everything real |

**In-memory, local development only:** the dev server keeps all data in process memory — it is
lost on exit and is never a place for real secrets.

## 7. Step-by-step walkthrough

The runnable example lives in [`examples/basic/README.md`](examples/basic/README.md). It starts a
throwaway dev server, writes the two reference policies, enables KV v2, issues a scoped token,
checks `vault token capabilities`, and demonstrates lookup/renew/revoke. Read-only checks are in
[`verify.sh`](verify.sh); teardown and rotation commands are in [`rotate-revoke.md`](rotate-revoke.md).

Quick reference of the inspection commands used everywhere in this repo:

```bash
vault status                              # seal state, HA mode, version
vault token lookup                        # TTL, policies, renewable for the current token
vault token capabilities secret/data/app/config   # effective capability for a path
vault secrets list -detailed              # mounts, plugin, default/max lease TTL
vault auth list -detailed                 # enabled auth methods
vault policy list                         # policies in storage
vault read sys/health                     # 200 active, 429 standby, 472/473/501/503 errors
```

API equivalents (same routes as the CLI):

```bash
curl -s -H "X-Vault-Token: $VAULT_TOKEN" "$VAULT_ADDR/v1/sys/health"
curl -s -H "X-Vault-Token: $VAULT_TOKEN" "$VAULT_ADDR/v1/sys/seal-status"
curl -s -X POST -H "X-Vault-Token: $VAULT_TOKEN" -d '{}' "$VAULT_ADDR/v1/auth/token/lookup-self"
```

## 8. Common failure modes

| Symptom | Likely cause | Fix |
|---|---|---|
| `permission denied` | Token lacks the capability on that exact path (KV v2 needs `secret/data/...`, and `secret/metadata/...` to list). | `vault token capabilities <path>`; compare with the policy. |
| `Vault is sealed` | Server restarted and was not unsealed; auto-unseal KMS access failed. | `vault status`, unseal with shares or fix KMS permissions. |
| `missing client token` | `VAULT_TOKEN` not exported in this shell. | `export VAULT_TOKEN="<TOKEN>"` (or log in via an auth method). |
| `lease not found` | Lease expired or was already revoked; the TTL is gone. | Re-authenticate / re-request the secret, then renew earlier (at ~2/3 of TTL). |
| `token is expired` | Token TTL passed; renewals are capped by `max_ttl`. | Re-authenticate; shorten work to fit inside `max_ttl`. |
| `connection refused` / certificate errors | Wrong `VAULT_ADDR`, TLS cert not trusted. | `vault status`; set `VAULT_CACERT` to the internal CA bundle. |
| `unsupported path` | Wrong engine mount path or API route prefix. | `vault secrets list`; check the mount path in the policy. |
| `invalid lease ID` / `code=400` on renew | Leases of non-renewable tokens (batch tokens) cannot be renewed. | Use service tokens for renewable workloads. |
| Dev server data vanished | `inmem` storage. | Expected; re-run the example. |

## 9. Enterprise notes

Features that only exist in **Vault Enterprise** (multi-tenant isolation, disaster-recovery
failover, performance replicas, HSM-backed key wrapping, policy-as-code governance, dual-control
approval workflows and others) are **not** part of this folder. They live under `enterprise/`
inside the relevant topic folder and are always marked **Vault Enterprise**:

- [Multi-tenant isolation](../operations/enterprise/namespaces/README.md)
- [Disaster-recovery failover](../operations/enterprise/dr-replication/README.md)
- [Performance replicas](../operations/enterprise/performance-replication/README.md)
- [HSM key wrapping](../operations/enterprise/seal-wrap/README.md)
- [Policy-as-code guardrails](../operations/enterprise/sentinel/README.md)

## 10. Security notes

- Never commit unseal shares, root tokens or real secret values; this repo uses placeholders
  `<UNSEAL_KEY>`, `<ROOT_TOKEN>`, `$VAULT_TOKEN` and `changeme`.
- Prefer dynamic, short-lived credentials over long-lived static KV values.
- Enable audit devices before serving real workloads ([`operations/audit/`](../operations/audit/README.md)).
- Keep `VAULT_ADDR` on HTTPS and pin an internal CA with `VAULT_CACERT`.

## 11. Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Verification: [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Use cases: [C1.14 lease renewal and revocation](../use-cases/common/C1.14-lease-renew-revoke-basics.md),
  [C1.15 token and policy troubleshooting](../use-cases/common/C1.15-token-policy-troubleshooting.md),
  [M1.8 policy architecture](../use-cases/mid/M1.8-policy-architecture-templated.md),
  [H1.3 policy as code CI](../use-cases/heavy/H1.3-policy-as-code-ci.md)
