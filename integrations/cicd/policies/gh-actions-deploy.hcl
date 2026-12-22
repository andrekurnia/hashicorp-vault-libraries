# ---------------------------------------------------------------------------
# gh-actions-deploy.hcl — Vault policy for GitHub Actions OIDC deployments
# ---------------------------------------------------------------------------
# Attached to tokens issued by the JWT auth role `gh-actions-deploy` on the
# `auth/jwt/` mount (issuer https://token.actions.githubusercontent.com).
#
# Write it with:
#   vault policy write gh-actions-deploy policies/gh-actions-deploy.hcl
#
# Least privilege:
#   * one login endpoint so the workflow can exchange its GitHub OIDC JWT for a
#     short-lived Vault token (role `gh-actions-deploy`, TTL 10m, max 20m);
#   * read-only access to the CI secrets tree under KV v2 mount `secret/`.
#   * no write, delete, list or sudo capabilities anywhere.
# Prefer dynamic secrets (for example a database or cloud credentials role) over
# static KV values when the CI job can use them: replace the secret/data/ci/*
# rule with a read-only rule naming the exact credentials path, such as
# "database/creds/ci-deploy" or "aws/creds/ci-deploy".
# ---------------------------------------------------------------------------

# Allow a GitHub Actions workflow to log in through the JWT auth method:
# POST /v1/auth/jwt/login with the workflow's OIDC JWT and role=gh-actions-deploy.
# Vault checks the role's bound_audiences and bound_claims before issuing a token.
path "auth/jwt/login" {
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
