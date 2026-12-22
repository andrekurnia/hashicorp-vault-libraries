# Rotation and revocation — CI/CD OIDC (JWT auth) integration

There is no shared static credential in this pattern, so "rotation" means changing role bindings and policies, while "revocation" means invalidating tokens and leases that Vault has already issued. This page collects the exact commands. Placeholders only: replace `<GITHUB_ORG>`, `<REPO>`, `<GROUP>`, `<PROJECT>`, `<VAULT_ADDR>`, `<ACCESSOR>`.

Run Vault commands with `VAULT_ADDR` and an administrative `VAULT_TOKEN` exported.

## 1. Rotate role bindings (repository, project, branch, audience)

Roles are replaced in place by writing the full JSON again, or removed with `vault delete` and recreated. Do this whenever a repository or project is renamed, a deploy branch changes, or you want to revoke trust from a workload.

GitHub role — delete, then recreate with the new bindings:

```bash
vault delete auth/jwt/role/gh-actions-deploy

vault write auth/jwt/role/gh-actions-deploy - <<EOF
{
  "role_type": "jwt",
  "user_claim": "repository",
  "bound_audiences": ["https://github.com/<GITHUB_ORG>"],
  "bound_claims": {
    "repository": "<GITHUB_ORG>/<REPO>",
    "ref": "refs/heads/main"
  },
  "token_policies": ["gh-actions-deploy"],
  "token_ttl": "10m",
  "token_max_ttl": "20m"
}
EOF
```

GitLab role — delete, then recreate:

```bash
vault delete auth/jwt-gitlab/role/gitlab-deploy

vault write auth/jwt-gitlab/role/gitlab-deploy - <<EOF
{
  "role_type": "jwt",
  "user_claim": "project_path",
  "bound_audiences": ["https://<VAULT_ADDR>"],
  "bound_claims": {
    "project_path": "<GROUP>/<PROJECT>",
    "ref_protected": "true"
  },
  "token_policies": ["gitlab-deploy"],
  "token_ttl": "10m",
  "token_max_ttl": "20m"
}
EOF
```

If you only change `bound_audiences`, the audience in the CI job (`jwtGithubAudience` or `id_tokens: aud`) must change to the same string. To repoint the GitLab mount at a different issuer, rewrite its config (Vault contacts the new discovery URL immediately) and then rotate the role:

```bash
vault write auth/jwt-gitlab/config \
  oidc_discovery_url="https://gitlab.example.com" \
  bound_issuer="https://gitlab.example.com"
```

> Deleting or rewriting a role stops **new** logins that match the old bindings. Tokens already issued stay valid until their TTL (10 minutes) or `token_max_ttl` (20 minutes) runs out, or until revoked as shown below.

## 2. Rotate policies

```bash
vault policy write gh-actions-deploy policies/gh-actions-deploy.hcl
vault policy write gitlab-deploy policies/gitlab-deploy.hcl
vault policy read gh-actions-deploy
vault policy read gitlab-deploy
```

Overwriting a policy affects tokens issued from that point on; existing tokens keep the policy version they were created with until they expire or are revoked.

## 3. Revoke Vault tokens

```bash
# Revoke every token issued through the GitHub Actions JWT mount.
vault token revoke -mode path auth/jwt

# Revoke every token issued through the GitLab CI JWT mount.
vault token revoke -mode path auth/jwt-gitlab

# Revoke one token by its accessor (accessors are not secret; token values are never printed).
vault list auth/token/accessors
vault token revoke -accessor <ACCESSOR>
```

Use `-mode path` during incident response or when retiring a mount's roles: it invalidates tokens of jobs that are still running (those jobs must log in again, which only succeeds if their role and claims still match). Revoking by accessor is the surgical option for one job.

## 4. Revoke dynamic-secret leases

If you swapped the KV read for dynamic credentials (database, AWS, and so on), revoke outstanding credentials by lease prefix:

```bash
vault lease revoke -prefix database/creds/ci-deploy
vault lease revoke -prefix aws/creds/ci-deploy
```

Replace the prefixes with the credential paths your policies actually reference (`vault secrets list` shows the mounts). `vault lease revoke -prefix` revokes every lease below the prefix and asks the secrets engine to delete the backing credentials where supported.

## 5. Remove and disable resources

```bash
# Delete the roles.
vault delete auth/jwt/role/gh-actions-deploy
vault delete auth/jwt-gitlab/role/gitlab-deploy

# Disable the JWT auth mounts (destroys their config, roles and identity aliases).
vault auth disable jwt
vault auth disable jwt-gitlab

# Delete the policies.
vault policy delete gh-actions-deploy
vault policy delete gitlab-deploy

# Remove the example secret and (optionally) the KV mount.
vault kv metadata delete secret/ci/config
vault secrets disable secret/
```

Deleting the CI workflows (`.github/workflows/deploy-with-vault.yml`, `.gitlab-ci.yml`) is done in the application repository; no CI/CD variables need to be removed because none were stored.

## 6. Verify removal

```bash
vault auth list                 # jwt/ and jwt-gitlab/ no longer listed
vault policy list               # gh-actions-deploy and gitlab-deploy no longer listed
vault secrets list              # secret/ no longer listed after `vault secrets disable secret/`
vault token lookup -accessor <ACCESSOR>   # expect: token not found after revocation
```

Re-run `bash verify.sh` only after you have recreated the example; it is expected to report failures once the mounts are disabled.

## 7. Emergency checklist

| Situation | Immediate action |
| --- | --- |
| A repository or project should no longer deploy | Delete its role (section 1) or narrow `bound_claims` to the new repository/project/ref; revoke in-flight tokens with `vault token revoke -mode path auth/jwt` (or `auth/jwt-gitlab`). |
| A workflow file was changed maliciously on the bound branch | Rotate the role bindings (new audience or stricter `sub` claim), revoke tokens per mount, and review Vault audit logs for logins from the identity alias (`repository` or `project_path`). |
| A Vault token from a CI job leaked | It expires within `token_max_ttl` (20 minutes) and can only read `secret/data/ci/*`; revoke it early with `vault token revoke -accessor <ACCESSOR>`. Rotate the `ci/*` secret values with `vault kv put secret/ci/config ...`. |
| A secret under `secret/ci/*` leaked | Write a new version with `vault kv put secret/ci/config ...`, update the downstream systems that use it, and review who read it via Vault audit logs. |
| You need to stop all CI logins immediately | `vault auth disable jwt` and `vault auth disable jwt-gitlab` — this blocks every login at once regardless of role bindings. |
| A dynamic credentials role is abused | `vault lease revoke -prefix <path>` and delete or tighten the role that issues it. |
