# CI/CD integration — GitHub Actions and GitLab CI log in to Vault with OIDC (JWT auth)

**Edition:** Vault OSS and Vault Enterprise · **Minimum Vault version:** JWT auth method 0.11.1+; Vault 1.17+ recommended (stricter exact matching of `bound_audiences` when the JWT carries an `aud` claim).

## What it is

This folder shows how GitHub Actions and GitLab CI jobs obtain short-lived Vault tokens **without any stored Vault credentials**. Each CI platform issues a signed, short-lived OpenID Connect (OIDC) token, or "ID token", for every job. The job presents that token to Vault's JWT auth method, Vault verifies the signature against the issuer's published keys and checks the token's audience and claims against a role, and only then issues a short-lived Vault token with a least-privilege policy.

GitHub and GitLab are two different OIDC issuers, and a JWT auth mount validates tokens from exactly one issuer (`oidc_discovery_url`). The example therefore uses **two mounts**: `auth/jwt/` for GitHub Actions and `auth/jwt-gitlab/` for GitLab CI.

| File | Purpose |
| --- | --- |
| `policies/gh-actions-deploy.hcl` | Vault policy: log in at `auth/jwt/login`, read `secret/data/ci/*` and its metadata. |
| `policies/gitlab-deploy.hcl` | Vault policy: log in at `auth/jwt-gitlab/login`, read `secret/data/ci/*` and its metadata. |
| `config/vault-jwt-setup.sh` | Enables both JWT mounts, configures issuer URLs, writes policies and creates both roles with explicit TTLs. |
| `config/github-actions-deploy.yml` | GitHub Actions workflow using `hashicorp/vault-action@v3`, with a commented plain `curl` + `vault` CLI alternative. |
| `config/gitlab-ci.yml` | GitLab CI job using `id_tokens` and `vault write -field=token auth/jwt-gitlab/login ...`. |
| `examples/basic/README.md` | Ordered lab walkthrough against `vault server -dev`. |
| `verify.sh` | Read-only checks of mounts, issuer config, roles, TTLs and policies. |
| `rotate-revoke.md` | Change bindings, revoke tokens and leases, disable the mounts. |

## When to use it

- A GitHub Actions workflow or GitLab CI job needs secrets from Vault at build or deploy time.
- You want to remove long-lived Vault tokens from CI/CD variables and from CI configuration.
- You want per-job, short-lived credentials whose scope is bound to one repository (or project) and one protected branch.
- You want a uniform pattern: any OIDC-capable CI platform can use the same JWT auth method with its own mount.

## When NOT to use it

- **Your CI platform cannot issue OIDC tokens.** Use AppRole with response wrapping or another machine identity method instead.
- **The workload is not CI.** Kubernetes pods should use Kubernetes auth, cloud VMs should use cloud auth or AppRole, and humans should use a browser-based OIDC login flow — see [../../auth/oidc/README.md](../../auth/oidc/README.md).
- **You need Vault to accept arbitrary pre-issued JWTs from an identity provider you do not control.** This pattern relies on the CI platform being the trusted issuer; confirm the issuer URL and claims before binding them.
- **Your runners are untrusted or shared and you cannot restrict which branches run jobs.** Fix that with protected branches and environments first; the Vault role bindings only help if the CI platform's claims reflect who really ran the job.

## How it works

```text
  GitHub Actions job  /  GitLab CI job
        |  1. request a job-scoped OIDC token (aud = repo owner URL / Vault URL)
        v
  CI OIDC issuer  ----->  short-lived signed JWT
        |                 GitHub: iss=https://token.actions.githubusercontent.com
        |                         claims: aud, repository, ref, sub, ...
        |                 GitLab: iss=https://gitlab.example.com
        |                         claims: aud, project_path, ref, ref_protected, ...
        |  2. POST /v1/auth/jwt/login        (GitHub)
        |     POST /v1/auth/jwt-gitlab/login (GitLab)   body: { jwt, role }
        v
  Vault JWT auth mount
        |  3. fetch issuer keys from oidc_discovery_url, verify signature + iss
        |  4. role checks: role_type=jwt, user_claim present,
        |     bound_audiences match, bound_claims match
        |  5. issue Vault token: policies, token_ttl=10m, token_max_ttl=20m
        v
  CI job  -->  vault kv get / API call with the short-lived token
```

### GitHub Actions flow

1. The workflow declares `permissions: id-token: write` so GitHub will mint an OIDC token for the job.
2. `hashicorp/vault-action@v3` (or the commented `curl` + `vault` CLI alternative in `config/github-actions-deploy.yml`) requests the GitHub OIDC token with audience `https://github.com/<GITHUB_ORG>` — GitHub's default audience for a repository is its owner URL.
3. The action calls `POST /v1/auth/jwt/login` with `role: gh-actions-deploy`. Vault fetches GitHub's signing keys from `oidc_discovery_url = "https://token.actions.githubusercontent.com"`, verifies the JWT, checks `bound_audiences = ["https://github.com/<GITHUB_ORG>"]` and `bound_claims = { "repository": "<GITHUB_ORG>/<REPO>", "ref": "refs/heads/main" }`, and issues a token with policy `gh-actions-deploy`, `token_ttl = "10m"`, `token_max_ttl = "20m"`.
4. The workflow reads `secret/data/ci/config` key `token` into the `DEPLOY_TOKEN` environment variable. Neither the OIDC token nor the Vault token is ever written to a file or printed.

### GitLab CI flow

1. The job declares `id_tokens: VAULT_ID_TOKEN: { aud: "https://<VAULT_ADDR>" }`. GitLab mints an RS256-signed JWT for the job and exposes it as `$VAULT_ID_TOKEN`. Its lifetime is the job timeout, or 5 minutes if no timeout is set.
2. The job runs `vault write -field=token auth/jwt-gitlab/login role=gitlab-deploy jwt="$VAULT_ID_TOKEN"`, which is `POST /v1/auth/jwt-gitlab/login`.
3. Vault verifies the token against `oidc_discovery_url = "https://gitlab.example.com"` (replace with your GitLab URL), checks `bound_audiences = ["https://<VAULT_ADDR>"]`, `bound_claims = { "project_path": "<GROUP>/<PROJECT>", "ref_protected": "true" }`, and issues a token with policy `gitlab-deploy`, `token_ttl = "10m"`, `token_max_ttl = "20m"`.
4. The script exports the token as `VAULT_TOKEN` for the rest of the job and reads `secret/data/ci/config` key `token` into `DEPLOY_TOKEN`.

### Role parameters used

| Parameter | GitHub role `gh-actions-deploy` | GitLab role `gitlab-deploy` | Why |
| --- | --- | --- | --- |
| `role_type` | `jwt` | `jwt` | Pure JWT verification; no browser login. |
| `user_claim` | `repository` | `project_path` | Becomes the identity alias name; unique per repo/project. |
| `bound_audiences` | `https://github.com/<GITHUB_ORG>` | `https://<VAULT_ADDR>` | Must contain the JWT's `aud` value; stops tokens minted for another audience from being replayed. |
| `bound_claims` | `repository`, `ref` | `project_path`, `ref_protected` | Pin the workload to one repository/project and one protected ref. |
| `token_policies` | `["gh-actions-deploy"]` | `["gitlab-deploy"]` | Read-only policy from `policies/`. |
| `token_ttl` / `token_max_ttl` | `10m` / `20m` | `10m` / `20m` | Token expires quickly; renewals can never exceed 20 minutes. |

Useful variations:

- **Stricter GitHub binding:** bind the `sub` claim instead of separate claims, for example `{"sub": "repo:<GITHUB_ORG>/<REPO>:ref:refs/heads/main"}`, or allow a whole organisation with `bound_claims_type = "glob"` and `{"sub": "repo:<GITHUB_ORG>/*"}`. Glob matching is convenient but broader — prefer exact matches for deploy roles.
- **Stricter GitLab binding:** the default `sub` claim looks like `project_path:<group>/<project>:ref_type:branch:ref:<branch>`; `ref` is the short branch name, `ref_path` is the full ref (for example `refs/heads/main`), and `project_id` / `namespace_id` are stable numeric identifiers that survive renames. `project_path` is easy to read but changes if the project is renamed or moved.
- **`ref_protected` type:** GitLab's published sample payload encodes `ref_protected` as the string `"true"` / `"false"`, which is what `bound_claims` compares against. If your GitLab version emits a boolean, Vault compares the string form — verify the binding with a harmless test job before relying on it.
- **Leeway knobs:** roles also accept `clock_skew_leeway`, `expiration_leeway` and `not_before_leeway` (seconds) if issuer and Vault clocks drift. Leave them at their defaults unless you see clock-related failures.
- **Vault 1.17+:** when the JWT contains an `aud` claim, `bound_audiences` must exactly match at least one of its values. Older Vault versions were looser; always make the CI audience and the role's `bound_audiences` identical strings.

### Why no static tokens in CI

- A Vault token stored as a CI secret is a long-lived bearer credential: anyone who can read CI variables, fork a pipeline or read logs has it until it is revoked. There is nothing to rotate on a schedule.
- An OIDC token exists only for the duration of one job, is signed by the CI platform, and cannot be minted by anyone who cannot run a job in the bound repository/project and ref.
- The resulting Vault token lives at most 20 minutes and carries only the read-only policy, so the blast radius of a compromised job is small.
- Nothing in this folder needs to be rotated except the Vault role bindings and policies; there is no shared secret to leak.

## Prerequisites

- **Vault:** 0.11.1+ for the JWT auth method; 1.17+ recommended for the exact `bound_audiences` rule. A local `vault server -dev` (in-memory, local development only) is enough for the Vault-side setup; real GitHub or GitLab jobs need a Vault address their runners can reach over TLS.
- **Vault CLI** on the machine running `config/vault-jwt-setup.sh` and `verify.sh`; `curl` and `jq` optional.
- **Network from Vault:** Vault contacts the issuer's OIDC discovery endpoint when `auth/<mount>/config` is written — `https://token.actions.githubusercontent.com` for GitHub and your GitLab URL for GitLab. The placeholder `https://gitlab.example.com` will not resolve; override `GITLAB_ISSUER` for local work (see the walkthrough).
- **GitHub:** a repository where you can add a workflow under `.github/workflows/`, with the default branch named `main` (otherwise change `GITHUB_BRANCH_REF` and the workflow trigger together).
- **GitLab:** the `id_tokens` keyword is supported on GitLab.com and current self-managed releases; the runner needs an image with the `vault` CLI (the example uses `hashicorp/vault:1.17`, pin a version your platform approves) and network access to `VAULT_ADDR`.

## Step-by-step walkthrough

Full ordered commands: [`examples/basic/README.md`](examples/basic/README.md). Summary:

1. Start a local Vault dev server (in-memory, local development only) and export `VAULT_ADDR` and `VAULT_TOKEN`.
2. Enable KV v2 at `secret/` with explicit TTLs and write a placeholder CI secret:
   ```bash
   vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
     || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
   vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
   vault kv put secret/ci/config token=changeme
   ```
3. Configure Vault with [`config/vault-jwt-setup.sh`](config/vault-jwt-setup.sh):
   ```bash
   bash config/vault-jwt-setup.sh
   ```
   It enables `auth/jwt/` and `auth/jwt-gitlab/`, writes `oidc_discovery_url` + `bound_issuer` for each, writes both policies and creates both roles with `token_ttl = "10m"` and `token_max_ttl = "20m"`.
4. Copy [`config/github-actions-deploy.yml`](config/github-actions-deploy.yml) to `.github/workflows/deploy-with-vault.yml` in your repository and replace `<VAULT_ADDR>` and `<GITHUB_ORG>`.
5. Copy [`config/gitlab-ci.yml`](config/gitlab-ci.yml) to `.gitlab-ci.yml` in your GitLab project and replace `<VAULT_ADDR>`.
6. Push to `main`. Watch the job log: it logs in through the JWT mount, reads the secret into an environment variable and never prints it.
7. Run [`verify.sh`](verify.sh) to confirm the Vault-side configuration from the Vault host.

## Verification

```bash
vault auth list
# Expect: jwt/ and jwt-gitlab/ with Type jwt

vault read auth/jwt/config
# Expect: oidc_discovery_url  https://token.actions.githubusercontent.com

vault read auth/jwt/role/gh-actions-deploy
# Expect: bound_audiences [https://github.com/<GITHUB_ORG>]
#         bound_claims map[ref:refs/heads/main repository:<GITHUB_ORG>/<REPO>]
#         token_policies [gh-actions-deploy]  token_ttl 10m  token_max_ttl 20m

vault read auth/jwt-gitlab/role/gitlab-deploy
# Expect: bound_audiences [https://<VAULT_ADDR>]
#         bound_claims map[project_path:<GROUP>/<PROJECT> ref_protected:true]
#         token_policies [gitlab-deploy]  token_ttl 10m  token_max_ttl 20m

vault policy read gh-actions-deploy
vault policy read gitlab-deploy
# Expect: auth/jwt/login (or auth/jwt-gitlab/login), secret/data/ci/*, secret/metadata/ci/* — all read-only
```

Fail-closed check — a role must reject anything that is not a valid, matching JWT:

```bash
vault write auth/jwt/login role=gh-actions-deploy jwt="not-a-jwt"
# Expect: error ... invalid JWT / failed to verify — no token is issued
```

Run the read-only script [`verify.sh`](verify.sh): it checks both JWT mounts exist, that each config points at the expected issuer, that both roles carry the expected bindings and TTLs, and that both policies grant only the login endpoint and read access to `ci/*`. It prints `[OK]` / `[FAIL]` and never prints tokens.

## Rotation and revocation

There is no static CI credential to rotate; the moving parts are role bindings, policies and issued tokens. Full commands are in [`rotate-revoke.md`](rotate-revoke.md):

- **Change bindings** (new repository, project, branch or audience): delete and recreate the role with `vault write auth/jwt/role/gh-actions-deploy - <<EOF ... EOF` (or `vault delete auth/jwt/role/gh-actions-deploy` first). Old bindings stop working immediately; jobs with outdated claims fail closed.
- **Rotate policies:** `vault policy write gh-actions-deploy policies/gh-actions-deploy.hcl` replaces the policy definition; tokens created earlier keep the policy version they were issued with until revoked or expired.
- **Revoke tokens:** `vault token revoke -mode path auth/jwt` revokes every token issued through the GitHub mount; `vault token revoke -mode path auth/jwt-gitlab` does the same for GitLab; individual tokens can be revoked by accessor with `vault token revoke -accessor <ACCESSOR>`.
- **Revoke dynamic-secret leases:** if you swap the KV read for a dynamic credentials path, revoke outstanding credentials with `vault lease revoke -prefix <path>`.
- **Disable everything:** `vault auth disable jwt`, `vault auth disable jwt-gitlab`, then `vault policy delete gh-actions-deploy` and `vault policy delete gitlab-deploy`.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `invalid audience` / audience mismatch at login | The JWT `aud` does not match `bound_audiences` (exact match required on Vault 1.17+) | GitHub: make `jwtGithubAudience` and `bound_audiences` both `https://github.com/<GITHUB_ORG>`. GitLab: make `id_tokens: aud` and `bound_audiences` identical, including scheme and port. |
| `claim "repository" not found` or another missing-claim error | `bound_claims` names a claim the token does not carry, or `user_claim` is wrong for the issuer | GitHub tokens carry `repository`, `ref`, `sub`; GitLab ID tokens carry `project_path`, `ref`, `ref_path`, `ref_protected`. Read the actual claims in a test job and update the role. |
| `error checking oidc discovery URL` when writing `auth/jwt/config` | Vault cannot reach the issuer, or the URL is the unresolvable `https://gitlab.example.com` placeholder | Use the real GitHub URL or your own GitLab URL; in an offline lab export `GITLAB_ISSUER` to a reachable OIDC issuer before running the setup script. |
| GitHub job: `ACTIONS_ID_TOKEN_REQUEST_URL` is empty | Workflow is missing `permissions: id-token: write` | Add the permission block shown in `config/github-actions-deploy.yml`. |
| GitLab job: `VAULT_ID_TOKEN` is empty | `id_tokens:` block missing from the job, or GitLab version without `id_tokens` support | Add `id_tokens: VAULT_ID_TOKEN: { aud: "https://<VAULT_ADDR>" }` to the job; check the release notes for your GitLab version. |
| Login succeeds but the next command returns `permission denied` | Vault token expired (10 minutes) or the policy path does not match the KV v2 data path | Re-run the login step in the same job; confirm the policy grants `secret/data/ci/*` (with the `data/` segment), not `secret/ci/*`. |
| `token is not renewable` or token stops working after 20 minutes | The job ran longer than `token_max_ttl` | Keep deploys short; raise `token_max_ttl` deliberately (for example `"30m"`) rather than using long-lived tokens. |
| `failed to verify` / signature errors after a CI platform key rollover | Vault cached the issuer's old signing keys | Retry; if it persists confirm `oidc_discovery_url` is correct and the issuer is serving its discovery document. |

## Security notes

- **Least privilege by construction.** Both policies grant only the login endpoint (`create`, `update`) and `read` on `secret/data/ci/*` plus `secret/metadata/ci/*`. No write, delete, list or sudo anywhere; a compromised job can read CI config secrets for its branch and nothing else.
- **Short TTLs everywhere.** The CI-issued OIDC token lasts for one job. The Vault token lasts 10 minutes and cannot be renewed beyond 20 minutes. There is no long-lived secret material to rotate on a schedule.
- **Bind the audience.** Always set `bound_audiences` to the exact audience you request; otherwise a token minted for a different service could be replayed to Vault. Vault 1.17+ enforces exact matching when `aud` is present.
- **Bind the workload, not just the platform.** `bound_claims` pins the GitHub `repository` + `ref` (or `sub`) and the GitLab `project_path` + `ref_protected`. Without them, every repository or project on the same issuer could log in with the same role.
- **Blast radius.** A leaked Vault token can read `ci/*` for at most 20 minutes. A leaked role configuration (not a credential) only tells an attacker which claims to seek; they still need the CI platform to mint a matching JWT.
- **Swapping to dynamic secrets shrinks it further.** Replace the `secret/data/ci/*` rule with a read-only rule on an exact credentials path such as `database/creds/ci-deploy` or `aws/creds/ci-deploy`, and revoke the lease when the job ends. The use cases linked below walk through that pattern.
- **Workflow hygiene.** Pin `hashicorp/vault-action` to a reviewed version (or a commit SHA if your policy requires it), keep `permissions: contents: read`, never echo secrets, and avoid `pull_request_target` and other triggers that expose secrets to fork code. The plain `curl` + `vault` CLI alternative avoids third-party actions entirely if you need that.
- **TLS.** In real clusters `url` / `VAULT_ADDR` must be `https://`. `hashicorp/vault-action@v3` accepts a `caCertificate` input when Vault uses a private CA; the Vault CLI honours `VAULT_CACERT`.
- **Audit trail.** Vault audit devices record each JWT login with its identity alias name (`repository` or `project_path` claim). Allow audit log reviews to answer "which repository/project logged in, and when" — see [../../operations/audit/README.md](../../operations/audit/README.md).

## Related

- [JWT auth method](../../auth/jwt/README.md)
- [OIDC auth method (human browser login)](../../auth/oidc/README.md)
- [Vault core — policies, tokens and leases](../../vault-core/README.md)
- [Integrations: Vault Agent](../vault-agent/README.md)
- [Integrations: Terraform provider](../terraform/README.md)
- [Operations: audit devices](../../operations/audit/README.md)
- [Use case M1.6 — GitHub Actions OIDC to AWS credentials](../../use-cases/mid/M1.6-github-actions-oidc-aws-creds.md)
- [Use case M1.7 — GitLab CI OIDC to database credentials](../../use-cases/mid/M1.7-gitlab-ci-oidc-db-creds.md)
- [Use case C1.5 — dynamic PostgreSQL credentials](../../use-cases/common/C1.5-dynamic-postgresql-credentials.md)
- [Use case C1.8 — dynamic AWS credentials](../../use-cases/common/C1.8-dynamic-aws-credentials.md)
