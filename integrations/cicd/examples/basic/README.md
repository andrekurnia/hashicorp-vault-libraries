# Basic example — configure Vault for GitHub Actions and GitLab CI OIDC logins

This walkthrough prepares a local Vault server so that GitHub Actions and GitLab CI jobs can log in with their own OIDC tokens, creates a placeholder CI secret, and shows how to verify the Vault side. Real CI logins happen only inside GitHub or GitLab — this page walks through everything you can set up and check from your workstation.

> **Local development only.** `vault server -dev` keeps everything in memory on `127.0.0.1:8200`. Nothing here is suitable for production, and all data disappears when the process stops.

## Prerequisites

- `vault` CLI on `PATH` (0.11.1+ for JWT auth; 1.17+ recommended for exact `bound_audiences` matching).
- `jq` optional (not required by these steps).
- **Outbound HTTPS from the Vault process** to an OIDC issuer's discovery endpoint: `https://token.actions.githubusercontent.com` for GitHub, or your GitLab URL for GitLab. Vault fetches the issuer metadata when `auth/<mount>/config` is written. The `https://gitlab.example.com` placeholder in the script does not resolve, so Step 3 overrides it for the lab.
- Run every command from `integrations/cicd/` unless a step says otherwise.

## Step 1 — Start a local Vault dev server (terminal 1)

```bash
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

The dev server prints its Unseal Key and Initial Root Token. Copy the root token into your password manager; the placeholder below stands in for it. Leave the server running.

## Step 2 — Point the CLI at the dev server and store a placeholder CI secret (terminal 2)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"

vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/ci/config token=changeme
```

`changeme` is a placeholder value. The tune step records explicit `default_lease_ttl` and `max_lease_ttl` on the mount.

## Step 3 — Configure both JWT mounts, policies and roles

```bash
# In the lab, point the GitLab mount's issuer at the reachable GitHub OIDC
# issuer so Vault can fetch a discovery document. For a real deployment,
# export GITLAB_ISSUER="https://gitlab.example.com" (your own GitLab URL).
export GITLAB_ISSUER="https://token.actions.githubusercontent.com"

bash config/vault-jwt-setup.sh
```

What the script does (all of it idempotent):

- enables the JWT auth mount `auth/jwt/` and writes `auth/jwt/config` with `oidc_discovery_url = "https://token.actions.githubusercontent.com"` and the matching `bound_issuer`;
- enables a second JWT auth mount `auth/jwt-gitlab/` with `oidc_discovery_url` and `bound_issuer` set from `GITLAB_ISSUER`;
- writes the Vault policies `gh-actions-deploy` and `gitlab-deploy` from `policies/`;
- creates `auth/jwt/role/gh-actions-deploy` (audience `https://github.com/<GITHUB_ORG>`, claims `repository` and `ref`, `token_ttl` 10m, `token_max_ttl` 20m) and `auth/jwt-gitlab/role/gitlab-deploy` (audience `https://<VAULT_ADDR>`, claims `project_path` and `ref_protected`, `token_ttl` 10m, `token_max_ttl` 20m).

The default placeholder bindings never match a real CI token, so the configuration fails closed until you replace them. To bind real identities without editing the script, export overrides first, for example:

```bash
export GITHUB_ORG="<GITHUB_ORG>"
export GITHUB_REPO="<GITHUB_ORG>/<REPO>"
export GITHUB_BRANCH_REF="refs/heads/main"
export GITLAB_PROJECT_PATH="<GROUP>/<PROJECT>"
export GITLAB_AUDIENCE="https://<VAULT_ADDR>"
```

For a real deployment also set `GITLAB_ISSUER` to your GitLab URL before re-running the script.

## Step 4 — Confirm the login endpoint fails closed

No runner can produce a valid GitHub or GitLab OIDC token from your workstation, so use this negative test to confirm Vault rejects anything else:

```bash
vault write auth/jwt/login role=gh-actions-deploy jwt="not-a-jwt"
# Expect an error (invalid JWT / failed to verify). No token is issued.
```

## Step 5 — Hand the CI configuration to your repositories

- **GitHub Actions:** copy `config/github-actions-deploy.yml` (that is [`../../config/github-actions-deploy.yml`](../../config/github-actions-deploy.yml)) to `.github/workflows/deploy-with-vault.yml` in your repository and replace `https://<VAULT_ADDR>` and `<GITHUB_ORG>`. The workflow needs `permissions: id-token: write`; it uses `hashicorp/vault-action@v3` (a commented `curl` + `vault` CLI alternative is included).
- **GitLab CI:** copy [`../../config/gitlab-ci.yml`](../../config/gitlab-ci.yml) to `.gitlab-ci.yml` in your project and replace `https://<VAULT_ADDR>`. The job requests an ID token with `id_tokens` and logs in at `auth/jwt-gitlab/login`.

You do not add any Vault token to CI/CD variables; there is nothing to store.

## Step 6 — Verify

From `integrations/cicd/` run the read-only checks:

```bash
bash verify.sh
```

(That is [`../../verify.sh`](../../verify.sh); from `examples/basic/` run it as `bash ../../verify.sh`.) The script checks that both JWT mounts exist, that `auth/jwt/config` points at the GitHub issuer, that both roles carry the expected claims and explicit TTLs, that both policies cover the login endpoint and `secret/data/ci/`, and that secret metadata exists. Expected output ends with `RESULT: all checks passed`.

You can also spot-check by hand:

```bash
vault auth list
vault read auth/jwt/role/gh-actions-deploy
vault read auth/jwt-gitlab/role/gitlab-deploy
vault policy read gh-actions-deploy
```

## Step 7 — Rotate, revoke or tear down

Full procedures are in [`../../rotate-revoke.md`](../../rotate-revoke.md): update role bindings, rewrite policies, revoke tokens per mount, revoke dynamic-secret leases, and disable the mounts.

Quick lab teardown:

```bash
# Stop the dev server with Ctrl-C in terminal 1; all in-memory objects are gone.
# On a real cluster the equivalent cleanup is:
#   vault auth disable jwt
#   vault auth disable jwt-gitlab
#   vault policy delete gh-actions-deploy
#   vault policy delete gitlab-deploy
```

## What just happened

- **No static credential was created for CI.** The only things stored are Vault objects: two JWT auth mounts, two roles, two policies and a placeholder secret. GitHub and GitLab will mint a fresh, job-scoped OIDC token every time a workflow runs.
- **The trust is narrow.** Each role only accepts tokens whose `aud` equals its `bound_audiences`, and whose claims match `bound_claims` (repository + branch for GitHub, project + protected ref for GitLab). The `user_claim` (`repository` or `project_path`) names the identity alias in Vault's audit trail.
- **Blast radius is small and short-lived.** A logged-in job receives a token with a read-only policy on `secret/data/ci/*`, a 10-minute TTL and a 20-minute maximum. There is nothing long-lived to leak from CI settings, and a leaked session token expires within 20 minutes.
- **A wrong binding fails closed.** The placeholder bindings never match real tokens, and posting a bogus JWT returns an error without issuing a token.
- **For production**, replace the placeholders with your real org/repo/project, point `GITLAB_ISSUER` at your GitLab, give Vault a TLS listener that runners can reach (`https://<VAULT_ADDR>`), and consider replacing the KV read with a dynamic credentials path.
