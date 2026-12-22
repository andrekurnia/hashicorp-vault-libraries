#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# vault-jwt-setup.sh — configure Vault for GitHub Actions and GitLab CI OIDC
# ---------------------------------------------------------------------------
# Creates (idempotently):
#   * auth/jwt/          JWT auth mount for GitHub Actions
#                        (oidc_discovery_url = https://token.actions.githubusercontent.com)
#   * auth/jwt-gitlab/   JWT auth mount for GitLab CI
#                        (oidc_discovery_url = https://gitlab.example.com placeholder)
#   * auth/jwt/role/gh-actions-deploy
#   * auth/jwt-gitlab/role/gitlab-deploy
#   * Vault policies gh-actions-deploy and gitlab-deploy
#
# Why two mounts: each JWT auth mount has a single oidc_discovery_url (one
# issuer). GitHub and GitLab are different issuers, so each gets its own mount.
#
# Requires: vault CLI on PATH, VAULT_ADDR exported, and VAULT_TOKEN exported
# with permission to enable auth methods and write policies and roles.
#
# Vault contacts the issuer's OIDC discovery endpoint when auth/<mount>/config
# is written. The GitHub issuer is a public endpoint; for GitLab use your own
# GitLab URL. If the placeholder https://gitlab.example.com does not resolve
# from your machine (for example in an offline lab), export GITLAB_ISSUER to a
# reachable OIDC issuer before running this script.
#
# Placeholders: the defaults <GITHUB_ORG>, <GITHUB_ORG>/<REPO>, <GROUP>/<PROJECT>
# and https://<VAULT_ADDR> never match a real CI token, so an unedited run
# fails closed. Override them through the environment variables below or edit
# the defaults.
# ---------------------------------------------------------------------------
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR first (for example https://<VAULT_ADDR>)}"
if ! command -v vault >/dev/null 2>&1; then
  echo "ERROR: vault CLI not found on PATH" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POLICY_DIR="${SCRIPT_DIR}/../policies"

# Issuers used for oidc_discovery_url and bound_issuer.
GITHUB_ISSUER="${GITHUB_ISSUER:-https://token.actions.githubusercontent.com}"
GITLAB_ISSUER="${GITLAB_ISSUER:-https://gitlab.example.com}"

# Identities bound into the roles (replace with your own or export overrides).
GITHUB_ORG="${GITHUB_ORG:-<GITHUB_ORG>}"
GITHUB_REPO="${GITHUB_REPO:-<GITHUB_ORG>/<REPO>}"
GITHUB_BRANCH_REF="${GITHUB_BRANCH_REF:-refs/heads/main}"
GITLAB_PROJECT_PATH="${GITLAB_PROJECT_PATH:-<GROUP>/<PROJECT>}"
# Must equal the `aud` configured in the CI job's id_tokens / jwtGithubAudience
# (for GitHub the audience is https://github.com/<GITHUB_ORG>).
GITLAB_AUDIENCE="${GITLAB_AUDIENCE:-https://<VAULT_ADDR>}"

enable_jwt_mount() {
  local path="$1"
  if vault auth list -format=json | grep -q "\"${path}/\""; then
    echo "auth mount ${path}/ already enabled"
  else
    vault auth enable -path="${path}" jwt
  fi
}

echo "== Enabling JWT auth mounts =="
enable_jwt_mount jwt
enable_jwt_mount jwt-gitlab

echo "== Configuring issuers (oidc_discovery_url + bound_issuer) =="
# Pure JWT validation: no oidc_client_id / oidc_client_secret is needed because
# no human browser login is involved; Vault verifies the JWT signature against
# the issuer's published keys and checks audience and claims against the role.
vault write auth/jwt/config \
  oidc_discovery_url="${GITHUB_ISSUER}" \
  bound_issuer="${GITHUB_ISSUER}"

vault write auth/jwt-gitlab/config \
  oidc_discovery_url="${GITLAB_ISSUER}" \
  bound_issuer="${GITLAB_ISSUER}"

echo "== Writing least-privilege policies =="
vault policy write gh-actions-deploy "${POLICY_DIR}/gh-actions-deploy.hcl"
vault policy write gitlab-deploy "${POLICY_DIR}/gitlab-deploy.hcl"

echo "== Writing JWT roles (short TTLs, audience + claim bindings) =="
# CLI note: map-valued parameters such as bound_claims cannot be set field by
# field on the command line, so the full role is sent as JSON on stdin.
vault write auth/jwt/role/gh-actions-deploy - <<EOF
{
  "role_type": "jwt",
  "user_claim": "repository",
  "bound_audiences": ["https://github.com/${GITHUB_ORG}"],
  "bound_claims": {
    "repository": "${GITHUB_REPO}",
    "ref": "${GITHUB_BRANCH_REF}"
  },
  "token_policies": ["gh-actions-deploy"],
  "token_ttl": "10m",
  "token_max_ttl": "20m"
}
EOF

vault write auth/jwt-gitlab/role/gitlab-deploy - <<EOF
{
  "role_type": "jwt",
  "user_claim": "project_path",
  "bound_audiences": ["${GITLAB_AUDIENCE}"],
  "bound_claims": {
    "project_path": "${GITLAB_PROJECT_PATH}",
    "ref_protected": "true"
  },
  "token_policies": ["gitlab-deploy"],
  "token_ttl": "10m",
  "token_max_ttl": "20m"
}
EOF

echo
echo "Done. Configured:"
echo "  auth/jwt/config                      issuer ${GITHUB_ISSUER}"
echo "  auth/jwt/role/gh-actions-deploy       audience https://github.com/${GITHUB_ORG}, repository ${GITHUB_REPO}, ref ${GITHUB_BRANCH_REF}"
echo "  auth/jwt-gitlab/config               issuer ${GITLAB_ISSUER}"
echo "  auth/jwt-gitlab/role/gitlab-deploy    audience ${GITLAB_AUDIENCE}, project ${GITLAB_PROJECT_PATH}, ref_protected true"
echo "Token TTLs: 10m (max 20m) for both roles. Run verify.sh next."
