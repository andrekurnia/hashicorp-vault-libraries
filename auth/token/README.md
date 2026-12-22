# Token auth method — service, batch, orphan and role-scoped tokens

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ for the CLI flags shown (token roles and
batch tokens exist in every currently supported release; `vault token revoke -mode=path` is the
supported replacement for the old `-prefix` flag from 1.15 onward).

## What it is

Every request to Vault is authenticated by a **token**, and the `token` auth method is the built-in
store that mints and manages them. It is always mounted at `auth/token/` and cannot be disabled or
moved. This folder covers how to issue tokens safely: **service** vs **batch** tokens, **token
roles** that pre-approve what a caller may mint, explicit TTL caps, use limits, and revocation
through **accessors**.

## When to use it / When NOT to use it

**Use it when:**

- You need a short-lived, least-privilege token for a script, CI step or operator task.
- A workload has no machine identity (no Kubernetes service account, no OIDC/JWT issuer) and you
  need a scoped, expiring token instead of handing out a long-lived one.
- You want to delegate limited token minting through a **token role** instead of granting `sudo` on
  `auth/token/create`.
- You must cut off a leaked token without knowing its value — revoke by **accessor**.

**Do NOT use it when:**

- A platform identity is available: use [AppRole](../approle/README.md),
  [Kubernetes](../kubernetes/README.md), [JWT](../jwt/README.md) or [OIDC](../oidc/README.md)
  instead of manually distributing tokens.
- You need secrets at rest for an application: that is [KV](../../secrets/kv/README.md), not tokens.
- You are tempted to hand a human a long-lived token: use [OIDC](../oidc/README.md) or
  [LDAP](../ldap/README.md) login so the token is short-lived and tied to a real identity.

## How it works

```
 operator / app                    Vault token store (auth/token/)
 ────────────────                  ─────────────────────────────────
 vault token create -role=deployer ──► policy check: update on auth/token/create/deployer
                                        │
                                        ├─ role rules: allowed_policies, type, orphan, TTL cap
                                        ├─ issue token  ──► response: id + accessor + ttl + policies
                                        ▼
 caller uses token ──► every request: lookup token ─► check ACL ─► audit ─► backend
                                        │
 vault list auth/token/accessors  ──────┤ (sudo) list accessors, never token IDs
 vault token revoke -accessor <ID> ─────┴─► token + its children + its leases revoked immediately
```

| Concept | Meaning |
|---|---|
| **Service token** | Stored on disk (encrypted), renewable up to `max_ttl`, has an accessor, can create child tokens. The default. |
| **Batch token** | Not persisted; carries its own sealed data, fixed TTL, **not renewable**, cannot create child tokens, no accessor. Cheap and scalable; use short TTLs. |
| **Orphan token** | Has no parent. Revoking the parent does not revoke it. Creating one directly needs root or `sudo` on `auth/token/create`; a role with `orphan=true` can mint them for you. |
| **Token role** | A policy-controlled template at `auth/token/roles/<name>` that lets a non-root caller create tokens with *pre-approved* properties. |
| **Explicit max TTL** | A hard cap on the token's total lifetime that renewals can never pass, independent of mount `max_ttl`. |
| **Use limit** | Maximum number of requests a token may make (`-use-limit`); `0` = unlimited. |
| **Accessor** | A non-secret handle for a service token, used to look up or revoke it without knowing its value. |
| **`default` policy** | Attached to every token unless `-no-default-policy` is used. It already grants self-service: `auth/token/lookup-self` (read), `auth/token/renew-self` (update), `auth/token/revoke-self` (update) and `sys/capabilities-self` (update). |

Token **roles** are the least-privilege way to delegate minting. The role lives at
`auth/token/roles/<name>`; creating a token against it calls `auth/token/create/<name>`, so the
caller only needs `create` + `update` on that exact path:

| Role field | Effect |
|---|---|
| `allowed_policies` | Caller may request any subset of these policies (they bypass the "subset of my own policies" rule); added to the token when no policies are requested. |
| `allowed_policies_glob` | Same, with name globs; **not** added automatically when no policies are requested. |
| `disallowed_policies` | Requesting any of these fails; listing `default` prevents `default` from being auto-added. |
| `orphan` | Tokens minted against the role are orphaned (no parent). |
| `renewable` | Whether minted tokens may be renewed. |
| `token_type` | `service`, `batch`, `default-service` or `default-batch`. |
| `token_explicit_max_ttl` | Hard cap on the explicit max TTL a caller may request. |
| `token_num_uses` | Cap on `-use-limit` for minted tokens (`0` = unlimited). |
| `token_period` | Maximum period a caller may request for periodic tokens (periodic tokens require sudo and should be rare). |
| `token_no_default_policy` | Do not attach `default` to minted tokens. |

Token roles do not have `token_ttl` / `token_max_ttl` fields: the TTL is requested at creation time
(`-ttl`, `-explicit-max-ttl`) and capped by the role's `token_explicit_max_ttl` and the mount's
`max_lease_ttl`.

## Prerequisites

- Vault OSS 1.15+ and the `vault` CLI on `PATH`; `jq` optional.
- No cluster is required: the walkthrough in [`examples/basic/README.md`](examples/basic/README.md)
  runs against an **in-memory dev server** (`vault server -dev`, local development only).
- In production the token store inherits the `default_lease_ttl` / `max_lease_ttl` of Vault's
  top-level configuration; the store itself is not tuned with `vault auth tune`.

## Step-by-step walkthrough

The full ordered walkthrough is in [`examples/basic/README.md`](examples/basic/README.md). It:

1. Starts an in-memory dev server and exports `VAULT_ADDR` / `VAULT_TOKEN`.
2. Writes the reference policies from [`policies/`](policies/):
   - [`policies/app-read-config.hcl`](policies/app-read-config.hcl) — read-only KV v2 consumer that
     tokens minted against the role receive.
   - [`policies/token-role-deployer.hcl`](policies/token-role-deployer.hcl) — lets a non-root caller
     create tokens against the `deployer` token role.
   - [`policies/token-ops-auditor.hcl`](policies/token-ops-auditor.hcl) — list accessors, look up and
     revoke tokens by accessor.
3. Enables KV v2 at `secret/` with explicit lease TTLs and stores one non-sensitive placeholder.
4. Creates the token role `deployer` from [`config/token-role-deployer.json`](config/token-role-deployer.json)
   (or the equivalent CLI flags).
5. Mints a **service** token against the role with `-ttl` and `-explicit-max-ttl`, checks it with
   `vault token capabilities`, then mints a **batch** token and a **one-shot** token to compare.
6. Looks the token up, renews it, finds its accessor and revokes it by accessor.

Core commands (copy in order against the dev server):

```bash
# Token role with pre-approved policies, type and hard TTL cap.
vault write auth/token/roles/deployer \
  allowed_policies="app-read-config" \
  disallowed_policies="root,token-role-deployer,token-ops-auditor" \
  orphan=false renewable=true token_type=service \
  token_explicit_max_ttl=4h token_num_uses=0 token_no_default_policy=false

# Mint a service token against the role: 15 minute TTL, hard cap 1 hour.
vault token create -role=deployer -ttl=15m -explicit-max-ttl=1h -display-name=demo-deployer

# Ask what a token may do before using it.
vault token capabilities "<TOKEN>" secret/data/app/config

# Look up, renew and revoke without ever printing the token ID.
vault token lookup -accessor "<ACCESSOR>"
vault token renew "<TOKEN>"
vault token revoke -accessor "<ACCESSOR>"
```

## Verification

Run [`verify.sh`](verify.sh) (read-only) and compare with the expected shapes:

```bash
bash verify.sh
```

Expected output shape:

- `[OK] token role deployer exists` and a filtered view of the role: `token_type=service`,
  `token_explicit_max_ttl=4h`, `allowed_policies=[app-read-config]`, `orphan=false`, `renewable=true`.
- `[OK] policy app-read-config exists`, `[OK] policy token-role-deployer exists`,
  `[OK] policy token-ops-auditor exists`.
- Capability probes for the current token on `secret/data/app/config` and
  `auth/token/create/deployer`.
- `vault token lookup -format=json` fields `display_name`, `policies`, `ttl`, `renewable`,
  `explicit_max_ttl`, `type`, `num_uses`.

`verify.sh` never prints token values, accessors or secret data — only metadata.

## Rotation and revocation

- **Revoke by accessor** when you no longer have (or never had) the token value:
  `vault list auth/token/accessors` (needs sudo) → `vault token revoke -accessor <ACCESSOR>`.
- **Revoke by value:** `vault token revoke "<TOKEN>"` — also revokes child tokens and the leases
  they created.
- **Revoke everything minted by a role:** `vault token revoke -mode=path "auth/token/create/deployer"`
  (tokens minted against a role carry the role name in their path, so prefix revocation targets them).
- **Rotate the role:** bump `token_explicit_max_ttl` or change `allowed_policies` with another
  `vault write auth/token/roles/deployer ...`; existing tokens keep their old TTL until revoked.
- **Rotate the token itself:** issue a replacement, switch the consumer, then revoke the old accessor.
- **Batch tokens** cannot be revoked early; keep their TTLs short so rotation is simply "wait for
  expiry, issue a new one".

Exact commands, including role deletion and policy cleanup, are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `permission denied` on `vault token create -policy=x` | The caller does not hold policy `x`; a token may only create children with a subset of its own policies. | Use a token role (`auth/token/create/<role>`) or grant the parent the policy. |
| `permission denied` on `vault token create -orphan` | Orphan creation needs root or `sudo` on `auth/token/create`. | Mint through a role with `orphan=true`, or have an operator create it. |
| `permission denied` on `vault token create -period=...` | Periodic tokens require root or `sudo` on `auth/token/create`. | Avoid periodic tokens; renew a normal service token at ~2/3 of its TTL instead. |
| `permission denied` listing `auth/token/accessors` | Listing accessors is root-protected and needs `sudo` on `auth/token/accessors`. | Use an operator policy such as [`policies/token-ops-auditor.hcl`](policies/token-ops-auditor.hcl). |
| `token is expired` / 403 after some use | TTL passed, `-explicit-max-ttl` reached, or `-use-limit` exhausted. | Mint a new token; remember `lookup-self` and renewals also count against the use limit. |
| Batch token disappears or cannot be renewed | Batch tokens are not renewable and cannot be revoked early. | Expected: use short `-ttl` values and re-authenticate; use a service token if renewal is required. |
| `vault token lookup` shows empty accessor for a batch token | Batch tokens are not persisted and have no accessor. | Track batch tokens by `display_name` metadata in audit logs, or use service tokens. |
| Token role created but caller still denied | The caller lacks `create` + `update` on `auth/token/create/<role>`. | Attach a policy like [`policies/token-role-deployer.hcl`](policies/token-role-deployer.hcl). |

## Security notes

- **Short TTL first, renewal second.** Prefer `-ttl=10m..1h` with `-explicit-max-ttl` close to the
  task duration; renew at ~2/3 of TTL if the task runs longer.
- **No `sudo` for workloads.** The only `sudo` in this folder is `list` on `auth/token/accessors`
  in the human operator policy [`policies/token-ops-auditor.hcl`](policies/token-ops-auditor.hcl);
  the comment directly above that block explains why (the endpoint is root-protected). Never grant
  a human or app `sudo` on `auth/token/create` just to mint tokens — write a token role instead.
- **Blast radius:** a token role bounds what a compromised caller can mint (`allowed_policies`,
  `token_explicit_max_ttl`, `token_num_uses`, optional `orphan=false`). Keep `disallowed_policies`
  including `root` and any admin policies.
- **Accessors are sensitive enough:** anyone with `sudo` on `auth/token/accessors` can revoke large
  numbers of tokens at once. Grant `token-ops-auditor` only to operators.
- **Orphan tokens escape the revocation tree.** Use them sparingly; prefer parented tokens so
  revoking the parent cleans up children and leases.
- Placeholders only in this repo: `<ROOT_TOKEN>`, `$VAULT_TOKEN`, `changeme`. Never paste a real
  token into documentation or shell history; `vault token create -field=token > /tmp/<file>` with
  `chmod 600` limits exposure on disk.
- Enterprise-only controls (multi-tenant isolation, policy-as-code guardrails, control-of-approval
  workflows, HSM-backed key wrapping) are out of scope here and live under `operations/enterprise/`.

## Related

- Sibling auth methods: [AppRole](../approle/README.md) · [Kubernetes](../kubernetes/README.md) ·
  [JWT](../jwt/README.md) · [OIDC](../oidc/README.md) · [LDAP](../ldap/README.md)
- Foundations: [vault-core](../../vault-core/README.md) (token model, leases, policy language)
- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Verification: [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Use cases: [C1.14 lease renew and revoke basics](../../use-cases/common/C1.14-lease-renew-revoke-basics.md) ·
  [C1.15 token and policy troubleshooting](../../use-cases/common/C1.15-token-policy-troubleshooting.md) ·
  [M1.8 policy architecture](../../use-cases/mid/M1.8-policy-architecture-templated.md)
