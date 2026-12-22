# JWT auth method — short-lived tokens for CI jobs and machine identities

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ for the CLI behaviour shown. JWT auth
itself has shipped since Vault 0.8; `role_type`, `bound_audiences`, `bound_claims`,
`claim_mappings`, `bound_issuer` and `default_role` are long-standing fields. The issuer-matching
config field is **`bound_issuer`** (the current API has no `jwt_issuer` field; if a guide mentions
it, it maps to `bound_issuer`).

## What it is

The **JWT auth method** lets a machine prove who it is by presenting a **signed JSON Web Token
(JWT)** issued by a trusted external authority — typically a CI/CD platform or an internal token
service — and exchanges it for a short-lived Vault token.

Vault validates the JWT **locally and cryptographically**:

1. signature against a configured public key (`jwt_validation_pubkeys`), a JWKS endpoint
   (`jwks_url`) or an OIDC discovery document (`oidc_discovery_url`);
2. `iss` against the config-level `bound_issuer`;
3. `aud` against the role's `bound_audiences`;
4. extra claims against `bound_claims` / `bound_subject`;
5. `nbf` / `exp` with small clock-skew leeway.

No Vault credential, password or SecretID ever reaches the CI job — the platform's signed JWT *is*
the credential, and it expires in minutes.

## When to use it / When NOT to use it

**Use it when:**

- A CI/CD platform (or identity provider) can mint JWTs with a stable issuer, an audience you
  choose, and claims describing the workload (repository, branch, pipeline, environment).
- You want **zero stored secrets**: no Vault token in CI variables, no SecretID, no long-lived
  key — only a JWT that the job obtains from its platform at run time.
- Workloads outside Kubernetes need machine identity and your token issuer uses JWT (for Kubernetes
  pods, prefer [Kubernetes auth](../kubernetes/README.md); for human browser login, use
  [OIDC](../oidc/README.md)).

**Do NOT use it when:**

- You only have a private key and no issuer (or every job mints its own JWT): that is closer to
  [AppRole](../approle/README.md) with wrapped SecretIDs, or a JWT role with static
  `jwt_validation_pubkeys` and tight `bound_claims`.
- A human is logging in through a browser: use the [OIDC auth method](../oidc/README.md).
- Your JWT lacks an audience or discriminating claims: a JWT that only says "issued by CI" would
  let *any* job log in as *any* workload. Add `aud`, `bound_claims` (repository, ref, environment)
  before enabling the role.
- You are running on Kubernetes with a ServiceAccount: the Kubernetes auth method is more direct.

## How it works

```
 CI job ──(platform injects signed JWT: iss, aud, sub, repo, ref, exp)──┐
                                                                        ▼
 vault write -field=token auth/jwt/login role=ci-deploy jwt="$CI_JWT"
        │
        ▼  Vault (auth/jwt/):
        │   1. config: signature key (jwks_url | oidc_discovery_url | jwt_validation_pubkeys)
        │              + bound_issuer + jwt_supported_algs
        │   2. role ci-deploy: role_type=jwt, user_claim=sub,
        │              bound_audiences=[vault], bound_claims={ref, repository}
        │   3. verify signature, iss, aud, bound_claims, exp/nbf
        │   4. map claim "job" -> token metadata "ci_job"
        ▼
 Vault token: policies [ci-config-reader, default], ttl 10m, max 30m
        │
        └─► read secret/data/ci/config
```

| Config field | Meaning | Used here |
|---|---|---|
| `jwt_validation_pubkeys` | PEM public keys for **local** signature checks; no network access. | Offline walkthrough (self-generated RSA key). |
| `jwks_url` | URL of a JWKS key set; Vault fetches it when config is written and refreshes as needed. | `config/jwt-auth-config.json` (production-style). |
| `oidc_discovery_url` | OIDC discovery base URL; Vault fetches `.well-known/openid-configuration` at config write. | Alternative for OIDC-style issuers. |
| `bound_issuer` | Exact value the JWT `iss` claim must equal. | Both models. |
| `jwt_supported_algs` | Allowed signing algorithms. JWT roles default to all supported algorithms; set `RS256` explicitly. | `["RS256"]`. |
| `default_role` | Role used when the login request omits `role`. | `ci-deploy`. |

Exactly **one** of `jwt_validation_pubkeys`, `jwks_url`, `jwks_pairs` or `oidc_discovery_url` may be
set. `jwks_url` and `oidc_discovery_url` are fetched **live when the config is written** — they fail
if Vault cannot reach the issuer; `jwt_validation_pubkeys` is parsed locally and works offline.

| Role field | Meaning | Value in `config/jwt-role-ci-deploy.json` |
|---|---|---|
| `role_type` | `"jwt"` for machine tokens. (`"oidc"` is the browser login flow; `/auth/jwt/login` rejects OIDC roles.) | `jwt` |
| `user_claim` | Claim used as the identity alias name. Required. | `sub` |
| `bound_audiences` | Accepted `aud` values. A JWT role with an `aud` claim **must** bind audiences, or login fails. | `["vault"]` |
| `bound_claims` | Claims that must match exactly (or glob with `bound_claims_type="glob"`). | `ref`, `repository` |
| `claim_mappings` | Map of source claim → token metadata key; claim values must be strings. | `job` → `ci_job` |
| `token_policies` | Policies attached to issued tokens. | `["ci-config-reader"]` |
| `token_ttl` / `token_max_ttl` | Token lifetime and hard renewal cap. | `10m` / `30m` |

## Prerequisites

- Vault OSS 1.15+ with the `vault` CLI on `PATH`; `openssl` (for the offline demo JWT);
  `jq` optional.
- No cluster, IdP or network is required for [`examples/basic/README.md`](examples/basic/README.md):
  it runs against an **in-memory dev server** (`vault server -dev`, in-memory, local development
  only), generates a throwaway RSA key pair, mints its own RS256 JWT and logs in with static
  `jwt_validation_pubkeys`. In production the JWT is minted by your CI platform and Vault is
  configured with `jwks_url` or `oidc_discovery_url`.
- Files:
  - [`policies/ci-config-reader.hcl`](policies/ci-config-reader.hcl) — read-only KV v2 consumer for CI.
  - [`policies/jwt-login.hcl`](policies/jwt-login.hcl) — permits `auth/jwt/login` from an
    already-tokenized caller (bootstrap/test only).
  - [`config/jwt-auth-config.json`](config/jwt-auth-config.json) — JWKS + `bound_issuer` config
    payload (production-style; requires network reachability to the issuer).
  - [`config/jwt-role-ci-deploy.json`](config/jwt-role-ci-deploy.json) — role `ci-deploy`.

## Step-by-step walkthrough

Full ordered steps, including how to mint the demo JWT with `openssl`, are in
[`examples/basic/README.md`](examples/basic/README.md). Summary:

1. Start the dev server, then `vault auth enable jwt` and
   `vault auth tune -default-lease-ttl=10m -max-lease-ttl=30m jwt/`.
2. Enable KV v2 at `secret/` (`-default-lease-ttl=1h -max-lease-ttl=24h`), write one placeholder at
   `secret/ci/config`, and write the two policies.
3. Generate a demo RSA key pair; configure JWT auth with the public key:

```bash
vault write auth/jwt/config \
  jwt_validation_pubkeys=@/tmp/jwt-demo/public.pem \
  bound_issuer="https://ci.example.internal" \
  jwt_supported_algs="RS256" \
  default_role="ci-deploy"
```

4. Create role `ci-deploy` from [`config/jwt-role-ci-deploy.json`](config/jwt-role-ci-deploy.json).
5. Mint a short-lived RS256 JWT whose claims match the role (`iss`, `aud`, `ref`, `repository`).
6. Log in and use the issued token:

```bash
# CI job: exchange the platform-signed JWT for a 10-minute Vault token.
vault write -field=token auth/jwt/login role=ci-deploy jwt="$CI_JWT" > /tmp/ci-token

# Use the token: read-only access to the CI config secret.
VAULT_TOKEN="$(cat /tmp/ci-token)" vault kv get secret/ci/config
```

7. Negative checks: wrong audience, wrong bound claim (`ref`) and a tampered/expired JWT are all
   rejected.

## Verification

Run the read-only check script and compare with the expected shapes:

```bash
bash verify.sh
```

Expected output shape:

- `[OK] jwt/ auth mount present` with `default_lease_ttl` `600` and `max_lease_ttl` `1800`.
- `[OK] policy ci-config-reader exists`, `[OK] policy jwt-login exists`.
- Config fields: `"bound_issuer"`, `"jwt_supported_algs"`, `"default_role"` (the public key list
  is shown only as a count, never as a value).
- Role fields: `"role_type": "jwt"`, `"user_claim": "sub"`, `"bound_audiences": ["vault"]`,
  `"bound_claims"`, `"claim_mappings"`, `"token_policies": ["ci-config-reader"]`,
  `"token_ttl": 600`, `"token_max_ttl": 1800`.
- Capability probes for the current token on `secret/data/ci/config` and `auth/jwt/login`.

`verify.sh` never prints JWTs, tokens or secret values — only mount, config, role, policy and token
metadata.

## Rotation and revocation

- **Rotate signing keys:** add the new public key alongside the old one
  (`jwt_validation_pubkeys=@old.pem,@new.pem` or a JWKS endpoint with overlapping keys), switch the
  CI platform to sign with the new key, then remove the old key from the config. With `jwks_url`,
  key rotation happens at the issuer and Vault picks up the new set automatically.
- **Rotate audience / claims:** update the role (`vault write auth/jwt/role/ci-deploy - < ...`).
  New constraints apply to the next login; already-issued tokens keep their TTL until expiry.
- **Rotate the role:** mint tokens under a new role name, switch CI to it, then delete the old role.
- **Revoke issued tokens:** `vault token revoke -mode=path "auth/jwt/login"` (Vault 1.15+) or per
  accessor: `vault list auth/token/accessors` (sudo) → `vault token revoke -accessor <ACCESSOR>`.
- **Revoke leases** created by those tokens: `vault lease revoke "<LEASE_ID>"` or
  `vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"`.
- **Disable the method:** `vault auth disable jwt/` — revokes every token it issued and removes its
  roles and config.

Exact commands are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `role with oidc role_type is not allowed` | The role was created without `role_type` (defaults to `oidc`) or explicitly as `oidc`. | Create the role with `role_type=jwt`. |
| `error validating token: ... aud claim does not match any bound audience` | JWT `aud` does not contain any `bound_audiences` value. | Mint the JWT with `aud` equal to the role's bound audience (here `vault`). |
| `audience claim found in JWT but no audiences bound to the role` | The JWT carries an `aud` claim but the role has no `bound_audiences`. | Set `bound_audiences` on the role. |
| `error validating claims: claim "ref" is missing` / `does not match any associated bound claim values` | The JWT lacks a bound claim or carries a different value (e.g. a feature branch instead of `refs/heads/main`). | Mint the JWT with the exact bound values, or set `bound_claims_type="glob"` and use glob values deliberately. |
| `error validating token: ...` with signature / verification failure | Wrong key configured, token signed with a different algorithm than `jwt_supported_algs`, or tampered token. | Use `jwt_validation_pubkeys=@public.pem` from the same key pair, `jwt_supported_algs="RS256"`, and do not edit the token after signing. |
| `error validating token: ... token is expired` / `issued at` error | `exp` in the past or `nbf`/`iat` too far in the future; clock skew exceeds the role leeway. | Mint with short lifetime (e.g. 5 minutes) and check clock sync; leeway fields `expiration_leeway`, `not_before_leeway`, `clock_skew_leeway` are available per role. |
| `role "ci-deploy" could not be found` | Role name typo, wrong mount path, or `default_role` not set and `role` omitted. | `vault list auth/jwt/role`; pass `role=ci-deploy` or set `default_role`. |
| Config write fails with a network/discovery error | `jwks_url` or `oidc_discovery_url` cannot be fetched by Vault at config-write time. | Check DNS/proxy/TLS from Vault; use `jwks_ca_pem` for a private CA; or use static `jwt_validation_pubkeys` instead. |
| `error configuring token validator` / missing key error | No or more than one of `jwt_validation_pubkeys`, `jwks_url`, `oidc_discovery_url` set. | Configure exactly one key source. |

## Security notes

- **Audience is the anti-replay control.** Without `bound_audiences`, a JWT minted for another
  service can be replayed to Vault (and a JWT role with an `aud` claim refuses to log in at all).
  Bind the exact audience your platform stamps for Vault.
- **Bound claims are the authorization boundary.** `repository` + `ref` (or pipeline/environment
  claims) stop a job in an unrelated repository or on an untrusted branch from obtaining the same
  role. Prefer exact matches; if you use `bound_claims_type="glob"`, keep patterns narrow.
- **Issuer pinning:** `bound_issuer` must equal the platform's exact `iss` value — this is what
  prevents a JWT from a different (possibly attacker-controlled) issuer with the same audience.
- **TTLs:** `token_ttl=10m`, `token_max_ttl=30m`. CI jobs are short; there is no reason for a longer
  token. `jwt_supported_algs=["RS256"]` avoids algorithm-confusion downgrades.
- **Least privilege:** issued tokens carry only `ci-config-reader` (+ `default` self-service): read
  one KV secret, list names under `ci/`.
- **Blast radius:** a leaked token reads `secret/data/ci/config` for at most 30 minutes; a leaked
  JWT can only mint that same token while it is valid (5 minutes in the demo) and only with
  matching `iss`, `aud` and claims.
- **Token metadata is not secret:** `claim_mappings` values land in token/alias metadata and audit
  logs. Map descriptive claims only (job name, environment), never secrets.
- **Key hygiene:** the demo private key is a throwaway in `/tmp/jwt-demo`; delete it. In production
  the signing key lives only in the CI/IAM platform, and Vault only ever holds public keys.
- Enterprise-only controls (multi-tenant isolation, policy-as-code guardrails, MFA) are out of
  scope here and live under `operations/enterprise/`.

## Related

- Use cases: [C1.15 token and policy troubleshooting](../../use-cases/common/C1.15-token-policy-troubleshooting.md) ·
  [C1.14 lease renew and revoke basics](../../use-cases/common/C1.14-lease-renew-revoke-basics.md)
- CI/CD integrations: [CI/CD patterns](../../integrations/cicd/README.md) ·
  [M1.6 GitHub Actions OIDC](../../use-cases/mid/M1.6-github-actions-oidc-aws-creds.md) ·
  [M1.7 GitLab CI OIDC](../../use-cases/mid/M1.7-gitlab-ci-oidc-db-creds.md)
- Sibling auth methods: [Token](../token/README.md) · [AppRole](../approle/README.md) ·
  [Kubernetes](../kubernetes/README.md) · [OIDC](../oidc/README.md) · [LDAP](../ldap/README.md)
- Foundations: [vault-core](../../vault-core/README.md)
- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verification:
  [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
