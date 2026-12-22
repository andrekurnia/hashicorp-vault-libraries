# ---------------------------------------------------------------------------
# gitlab-deploy.hcl — Vault policy for GitLab CI OIDC deployments
# ---------------------------------------------------------------------------
# Attached to tokens issued by the JWT auth role `gitlab-deploy` on the
# separate `auth/jwt-gitlab/` mount (issuer = your GitLab URL).
#
# Write it with:
#   vault policy write gitlab-deploy policies/gitlab-deploy.hcl
#
# Why a separate mount and login path? A JWT auth mount has exactly one
# oidc_discovery_url (one issuer). GitHub and GitLab are different issuers, so
# GitLab lives on its own mount and this policy names auth/jwt-gitlab/login.
#
# Least privilege:
#   * one login endpoint for the GitLab job's ID token;
#   * read-only access to the CI secrets tree under KV v2 mount `secret/`.
#   * no write, delete, list or sudo capabilities anywhere.
# Prefer dynamic secrets when the job can use them: replace the
# secret/data/ci/* rule with a read-only rule naming the exact credentials path,
# such as "database/creds/ci-deploy" or "aws/creds/ci-deploy".
# ---------------------------------------------------------------------------

# Allow a GitLab CI job to log in through the second JWT auth mount:
# POST /v1/auth/jwt-gitlab/login with the job's ID token and role=gitlab-deploy.
# Vault checks the role's bound_audiences and bound_claims before issuing a token.
path "auth/jwt-gitlab/login" {
  capabilities = ["create", "update"]
}

# Allow reading CI configuration secrets stored under the KV v2 data path.
# KV v2 keeps values under <mount>/data/<path>; this covers only ci/*.
path "secret/data/ci/*" {
  capabilities = ["read"]
}

# Allow reading version metadata (current version, custom metadata) for the
# same ci/* secrets. Metadata responses never contain secret values.
path "secret/metadata/ci/*" {
  capabilities = ["read"]
}
