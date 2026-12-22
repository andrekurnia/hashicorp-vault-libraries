# AppRole auth method — machine identity with RoleID and SecretID

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ (AppRole itself exists in every
currently supported release; CLI flags shown — `-wrap-ttl`, `-field`, `vault write <path> -` — behave
as described from 1.15 onward).

## What it is

**AppRole** is Vault's auth method for applications and services that have no built-in platform
identity. An application authenticates by presenting two pieces:

- a **RoleID** — an identifier of the role (not a secret by itself, but distributed narrowly);
- a **SecretID** — a single-use, expiring credential that proves the caller is allowed to log in.

Together they are exchanged at `auth/approle/login` for a short-lived, least-privilege Vault token.
AppRole is the classic "pull" model: the app (or its agent) fetches its credentials and logs in.
A trusted **orchestrator** can instead use the "push" model: it fetches a SecretID on the app's
behalf and delivers it **response-wrapped**, so the SecretID never travels in plaintext.

## When to use it / When NOT to use it

**Use it when:**

- A workload runs outside Kubernetes or any OIDC/JWT-capable platform and needs its own identity
  (VMs, bare metal, legacy CI runners, on-prem services).
- You can deliver SecretIDs through a trusted orchestrator, ideally wrapped (Vault Agent, CI job,
  configuration management, a deploy controller).
- You want short-lived tokens with a hard TTL cap, single-use SecretIDs and optional CIDR binding.

**Do NOT use it when:**

- The workload runs in Kubernetes: use [Kubernetes auth](../kubernetes/README.md) — the service
  account token is the identity and no SecretID distribution is needed.
- Your CI platform or IdP can issue OIDC/JWT tokens: use [JWT](../jwt/README.md) or
  [OIDC](../oidc/README.md) instead of storing a SecretID.
- A human is logging in: use [OIDC](../oidc/README.md) or [LDAP](../ldap/README.md).
- You cannot store or deliver a SecretID safely (e.g. a shared CI variable visible to everyone):
  fix delivery first; an unwrapped, long-lived, reusable SecretID is a standing password.

## How it works

```
 operator / orchestrator                     Vault (auth/approle/)
 ───────────────────────                     ─────────────────────
 vault write auth/approle/role/app ...  ──►  role "app": token_ttl 15m, token_max_ttl 1h,
                                             token_policies [app-read-config],
                                             secret_id_ttl 5m, secret_id_num_uses 1
 vault read .../role/app/role-id         ──►  RoleID (identifier; rotate by setting a new value)
 vault write -wrap-ttl=120s -f .../secret-id ─► SecretID inside a single-use wrapping token
      │  deliver wrapping token out-of-band
      ▼
 app: vault unwrap -field=secret_id <WRAPPING_TOKEN>  ──► SecretID (short TTL, 1 use)
      │
      └─ vault write auth/approle/login role_id=... secret_id=...  ──► Vault token (15m, max 1h)
```

| Piece | Secret? | Purpose | Default hardening in this folder |
|---|---|---|---|
| **RoleID** | No (identifier) | Tells Vault which role is being used. | Read on demand; can be replaced with a new custom value. |
| **SecretID** | **Yes** | Proves the caller may log in as the role. | `secret_id_num_uses=1`, `secret_id_ttl=5m`, delivered wrapped with a 120s wrapping TTL. |
| **Wrapping token** | **Yes** | Single-use envelope that carries the SecretID. | `-wrap-ttl=120s`; unwrapped once by the app. |
| **Vault token** | **Yes** | Access token for API calls. | `token_ttl=15m`, `token_max_ttl=1h`, only `app-read-config` + `default`. |

Role-only restrictions such as `secret_id_bound_cidrs` and `token_bound_cidrs` add network-layer
binding: a stolen SecretID is useless from an address outside the allowed CIDR blocks. They are
shown as commented options in the walkthrough because the local dev example logs in from
`127.0.0.1`.

## Prerequisites

- Vault OSS 1.15+ with the `vault` CLI on `PATH`; `jq` optional.
- No cluster is required: [`examples/basic/README.md`](examples/basic/README.md) runs against an
  **in-memory dev server** (`vault server -dev`, local development only).
- Files used:
  - [`policies/app-read-config.hcl`](policies/app-read-config.hcl) — read-only KV v2 consumer attached to
    tokens issued by the role.
  - [`policies/approle-login.hcl`](policies/approle-login.hcl) — lets an already-trusted caller
    perform `auth/approle/login` (e.g. a bootstrap job that holds RoleID + SecretID).
  - [`policies/secret-id-delivery.hcl`](policies/secret-id-delivery.hcl) — the orchestrator policy:
    read the RoleID and generate a SecretID for role `app`, nothing else.
  - [`config/approle-role-app.json`](config/approle-role-app.json) — role definition payload.
  - [`config/secret-id-request.json`](config/secret-id-request.json) — per-SecretID request payload
    (`ttl`, `num_uses`, `metadata` as a JSON-formatted string).

## Step-by-step walkthrough

The full ordered walkthrough is in [`examples/basic/README.md`](examples/basic/README.md). Summary:

1. Start the dev server, then `vault auth enable approle`.
2. Tune the mount: `vault auth tune -default-lease-ttl=15m -max-lease-ttl=1h approle/`.
3. Enable KV v2 at `secret/` with `-default-lease-ttl=1h -max-lease-ttl=24h`, write one placeholder,
   and write the three policies.
4. Create role `app` from [`config/approle-role-app.json`](config/approle-role-app.json).
5. Read the RoleID and generate a **response-wrapped** SecretID for the app; unwrap it as the app.
6. Log in with RoleID + SecretID and read the placeholder secret with the issued token.
7. Prove a SecretID is single-use, inspect/destroy SecretIDs by accessor, and revoke issued tokens.

Core commands (copy in order against the dev server):

```bash
# Mount: explicit default and max lease TTLs.
vault auth enable approle
vault auth tune -default-lease-ttl=15m -max-lease-ttl=1h approle/

# Role: short tokens, hard cap, single-use SecretIDs that expire in 5 minutes.
vault write auth/approle/role/app - < config/approle-role-app.json

# RoleID is read on demand (not stored in the app's config as a secret).
vault read -field=role_id auth/approle/role/app/role-id

# Orchestrator: generate a SecretID wrapped in a 120-second single-use wrapping token.
vault write -wrap-ttl=120s -f -field=wrapping_token auth/approle/role/app/secret-id

# App: unwrap to obtain the SecretID, then log in.
vault unwrap -field=secret_id "<WRAPPING_TOKEN>"
vault write -field=token auth/approle/login role_id="<ROLE_ID>" secret_id="<SECRET_ID>"
```

## Verification

Run the read-only check script and compare with the expected shapes:

```bash
bash verify.sh
```

Expected output shape:

- `[OK] approle/ auth mount present` with `default_lease_ttl` `900` and `max_lease_ttl` `3600`.
- `[OK] policy app-read-config exists`, `[OK] policy approle-login exists`,
  `[OK] policy secret-id-delivery exists`.
- Role fields: `"token_ttl": 900`, `"token_max_ttl": 3600`, `"token_policies": ["app-read-config"]`,
  `"secret_id_num_uses": 1`, `"secret_id_ttl": 300`, `"token_num_uses": 0`, `"bind_secret_id": true`.
- A count of outstanding SecretID accessors for role `app` (accessor values are not printed).
- Capability probes for the current token on `secret/data/app/config`, `auth/approle/login`,
  `auth/approle/role/app/role-id` and `auth/approle/role/app/secret-id`.

`verify.sh` never reads a SecretID, prints a SecretID, or reads secret values — only mount, role,
policy and token metadata. Full output expectations and a curl equivalent are in the walkthrough.

## Rotation and revocation

- **Rotate a SecretID:** generate a new wrapped SecretID, deliver it, let the app log in, then
  destroy the old one by accessor: `vault list auth/approle/role/app/secret-id` →
  `vault write auth/approle/role/app/secret-id-accessor/destroy secret_id_accessor=<ACCESSOR>`.
  With `secret_id_num_uses=1` the old SecretID is already spent after one login.
- **Rotate the RoleID:** `vault write auth/approle/role/app/role-id role_id="<NEW_ROLE_ID>"` sets a
  new value; the old RoleID stops matching the role immediately.
- **Revoke tokens issued by the role:** `vault list auth/token/accessors` (sudo) →
  `vault token revoke -accessor <ACCESSOR>`, or revoke the whole login path with
  `vault token revoke -mode=path "auth/approle/login"`.
- **Revoke leases created by those tokens:** `vault lease revoke -prefix <MOUNT>/creds/<ROLE>` or
  by lease ID — AppRole tokens create ordinary leases that can be revoked independently.
- **Disable the method:** `vault auth disable approle/` (also revokes every token it issued).

Exact commands and cleanup are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `invalid role or secret ID` on login | Wrong RoleID, destroyed/expired SecretID, or SecretID from a different role. | Re-read RoleID for the same role, generate a fresh SecretID, check `secret_id_ttl` and `secret_id_num_uses`. |
| Second login with the same SecretID fails | `secret_id_num_uses=1` — the SecretID is single-use by design. | Generate a new SecretID per login (or per app instance). |
| Login fails with a CIDR/source-address error | `secret_id_bound_cidrs` or `token_bound_cidrs` does not include the caller's IP. | Generate the SecretID with a `cidr_list` that is a **subset** of the role's `secret_id_bound_cidrs`, or connect from an allowed address. |
| `wrapping token is not valid or does not exist` | Wrapping TTL expired, token already unwrapped, or wrong token. | Keep `-wrap-ttl` short (e.g. 120s) and unwrap exactly once, immediately. |
| `permission denied` reading the RoleID or generating a SecretID | Caller lacks the ACL path (`auth/approle/role/app/role-id` read, `.../secret-id` update). | Attach [`policies/secret-id-delivery.hcl`](policies/secret-id-delivery.hcl) to the orchestrator. |
| `vault write .../secret-id` rejected with ttl/num_uses error | Per-SecretID `ttl` longer than `secret_id_ttl` or `num_uses` higher than `secret_id_num_uses`. | Request values at or below the role limits (here `ttl<=5m`, `num_uses<=1`). |
| `vault list .../secret-id` returns `No value found` | No live SecretIDs for the role. | Expected before the first generation or after all SecretIDs are used/destroyed. |
| Login succeeds without any SecretID | Role was created with `bind_secret_id=false`. | Never disable `bind_secret_id`; recreate the role with `bind_secret_id=true`. |

## Security notes

- **Least privilege:** the issued token carries only `app-read-config` (+ `default` for
  self-service). The orchestrator policy can read the RoleID and create SecretIDs for role `app`
  — nothing else, and it cannot log in by itself.
- **TTLs:** `token_ttl=15m` with `token_max_ttl=1h`; `secret_id_ttl=5m`; `secret_id_num_uses=1`;
  `-wrap-ttl=120s` on delivery. Short, single-use SecretIDs make replay attacks useless.
- **Wrapped delivery:** the trusted orchestrator generates the SecretID and hands the app only the
  **wrapping token**. Anyone who intercepts the wrapping token can use it once; keeping the TTL at
  ~2 minutes bounds that window. Never deliver an unwrapped SecretID by email, chat or a world-readable
  file.
- **Blast radius:** compromise of an app token is bounded to reading one KV secret (plus self
  lookup/renew/revoke from `default`) for at most 1 hour. Compromise of the orchestrator lets an
  attacker create SecretIDs for role `app` only.
- **CIDR binding:** in production set `secret_id_bound_cidrs` (and optionally `cidr_list` per
  SecretID) to the app's egress range, so a leaked SecretID cannot be redeemed elsewhere.
- **Metadata is not secret:** SecretID `metadata` is logged in plaintext in audit logs — put tags
  such as `issued_by` there, never credentials.
- **Humans:** never distribute AppRole credentials to people; use OIDC/LDAP.
- Enterprise-only controls (multi-tenant isolation, policy-as-code guardrails, MFA) are out of
  scope here and live under `operations/enterprise/`.

## Related

- Use cases: [C1.2 AppRole with response-wrapped SecretID](../../use-cases/common/C1.2-approle-wrapped-secret-id.md) ·
  [C1.14 lease renew and revoke basics](../../use-cases/common/C1.14-lease-renew-revoke-basics.md)
- Integrations: [Vault Agent response wrapping](../../integrations/vault-agent/README.md) ·
  [Vault Agent use case M1.12](../../use-cases/mid/M1.12-agent-approle-response-wrapping.md)
- Sibling auth methods: [Token](../token/README.md) · [Kubernetes](../kubernetes/README.md) ·
  [JWT](../jwt/README.md) · [OIDC](../oidc/README.md) · [LDAP](../ldap/README.md)
- Foundations: [vault-core](../../vault-core/README.md)
- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verification:
  [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
