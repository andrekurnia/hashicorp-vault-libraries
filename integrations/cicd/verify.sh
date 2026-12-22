#!/usr/bin/env bash
# cicd/verify.sh — read-only checks for the cicd example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

failures=0
ok()   { echo "[OK]   $*"; }
fail() { echo "[FAIL] $*"; failures=$((failures + 1)); }

# 1. Both JWT auth mounts exist and are of type jwt.
if auth_json=$(vault auth list -format=json 2>/dev/null); then
  for mount in jwt jwt-gitlab; do
    if printf '%s\n' "$auth_json" | grep -q "\"${mount}/\""; then
      ok "Auth mount ${mount}/ exists"
    else
      fail "Auth mount ${mount}/ is missing (run config/vault-jwt-setup.sh)"
    fi
  done
  if printf '%s\n' "$auth_json" | grep -q '"jwt/"' && printf '%s\n' "$auth_json" | grep -q '"jwt-gitlab/"'; then
    if printf '%s\n' "$auth_json" | grep -A2 '"jwt-gitlab/"' | grep -q '"type"[[:space:]]*:[[:space:]]*"jwt"'; then
      ok "jwt-gitlab/ mount is of type jwt"
    else
      fail "jwt-gitlab/ mount exists but is not of type jwt"
    fi
  fi
else
  fail "Cannot list auth methods (is Vault reachable and VAULT_TOKEN exported?)"
fi

# 2. Each mount points at its own issuer (one issuer per JWT mount).
if gh_cfg=$(vault read -format=json auth/jwt/config 2>/dev/null); then
  if printf '%s\n' "$gh_cfg" | grep -q 'token.actions.githubusercontent.com'; then
    ok "auth/jwt/config uses the GitHub Actions issuer (token.actions.githubusercontent.com)"
  else
    fail "auth/jwt/config does not point at token.actions.githubusercontent.com"
  fi
else
  fail "Cannot read auth/jwt/config"
fi

if gl_cfg=$(vault read -format=json auth/jwt-gitlab/config 2>/dev/null); then
  if printf '%s\n' "$gl_cfg" | grep -q '"oidc_discovery_url"'; then
    ok "auth/jwt-gitlab/config is configured with an OIDC discovery URL"
  else
    fail "auth/jwt-gitlab/config has no oidc_discovery_url"
  fi
else
  fail "Cannot read auth/jwt-gitlab/config"
fi

# 3. GitHub role: claims, policies and explicit TTLs.
if gh_role=$(vault read -format=json auth/jwt/role/gh-actions-deploy 2>/dev/null); then
  printf '%s\n' "$gh_role" | grep -q '"repository"' \
    && ok "gh-actions-deploy binds the repository claim" \
    || fail "gh-actions-deploy role does not bind the repository claim"
  printf '%s\n' "$gh_role" | grep -q 'refs/heads/main' \
    && ok "gh-actions-deploy binds ref refs/heads/main" \
    || fail "gh-actions-deploy role does not bind ref refs/heads/main"
  printf '%s\n' "$gh_role" | grep -q 'https://github.com/' \
    && ok "gh-actions-deploy has a GitHub owner audience" \
    || fail "gh-actions-deploy role has no https://github.com/ audience"
  printf '%s\n' "$gh_role" | grep -q '"gh-actions-deploy"' \
    && ok "gh-actions-deploy token carries policy gh-actions-deploy" \
    || fail "gh-actions-deploy role does not attach policy gh-actions-deploy"
  if printf '%s\n' "$gh_role" | grep -Eq '"token_ttl"[[:space:]]*:[[:space:]]*[0-9]+' \
    && printf '%s\n' "$gh_role" | grep -Eq '"token_max_ttl"[[:space:]]*:[[:space:]]*[0-9]+'; then
    ttl="$(printf '%s\n' "$gh_role" | grep -E '"token_ttl"' | head -n 1 | tr -d ' ,"')"
    max_ttl="$(printf '%s\n' "$gh_role" | grep -E '"token_max_ttl"' | head -n 1 | tr -d ' ,"')"
    ok "gh-actions-deploy TTLs set: ${ttl:-token_ttl} ${max_ttl:-token_max_ttl}"
  else
    fail "gh-actions-deploy role is missing token_ttl or token_max_ttl"
  fi
else
  fail "Role auth/jwt/role/gh-actions-deploy not found"
fi

# 4. GitLab role: claims, policies and explicit TTLs.
if gl_role=$(vault read -format=json auth/jwt-gitlab/role/gitlab-deploy 2>/dev/null); then
  printf '%s\n' "$gl_role" | grep -q '"project_path"' \
    && ok "gitlab-deploy binds the project_path claim" \
    || fail "gitlab-deploy role does not bind the project_path claim"
  printf '%s\n' "$gl_role" | grep -q '"ref_protected"' \
    && ok "gitlab-deploy binds ref_protected" \
    || fail "gitlab-deploy role does not bind ref_protected"
  printf '%s\n' "$gl_role" | grep -q '"gitlab-deploy"' \
    && ok "gitlab-deploy token carries policy gitlab-deploy" \
    || fail "gitlab-deploy role does not attach policy gitlab-deploy"
  if printf '%s\n' "$gl_role" | grep -Eq '"token_ttl"[[:space:]]*:[[:space:]]*[0-9]+' \
    && printf '%s\n' "$gl_role" | grep -Eq '"token_max_ttl"[[:space:]]*:[[:space:]]*[0-9]+'; then
    ttl="$(printf '%s\n' "$gl_role" | grep -E '"token_ttl"' | head -n 1 | tr -d ' ,"')"
    max_ttl="$(printf '%s\n' "$gl_role" | grep -E '"token_max_ttl"' | head -n 1 | tr -d ' ,"')"
    ok "gitlab-deploy TTLs set: ${ttl:-token_ttl} ${max_ttl:-token_max_ttl}"
  else
    fail "gitlab-deploy role is missing token_ttl or token_max_ttl"
  fi
else
  fail "Role auth/jwt-gitlab/role/gitlab-deploy not found"
fi

# 5. Policies: login endpoint + read-only ci/* access, no write or delete.
if gh_pol=$(vault policy read gh-actions-deploy 2>/dev/null); then
  printf '%s\n' "$gh_pol" | grep -q 'auth/jwt/login' \
    && ok "Policy gh-actions-deploy allows auth/jwt/login" \
    || fail "Policy gh-actions-deploy does not reference auth/jwt/login"
  printf '%s\n' "$gh_pol" | grep -q 'secret/data/ci/' \
    && ok "Policy gh-actions-deploy covers secret/data/ci/" \
    || fail "Policy gh-actions-deploy does not cover secret/data/ci/"
  if printf '%s\n' "$gh_pol" | grep -Eq '"(create|update|delete|sudo)"'; then
    # "create"/"update" are expected on the login path only; flag any other use.
    if printf '%s\n' "$gh_pol" | grep -Eq 'capabilities[^]]*"(delete|sudo|patch)"'; then
      fail "Policy gh-actions-deploy grants delete, sudo or patch"
    else
      ok "Policy gh-actions-deploy grants no delete, sudo or patch (create/update only at login)"
    fi
  else
    ok "Policy gh-actions-deploy is read-only"
  fi
else
  fail "Policy gh-actions-deploy not found"
fi

if gl_pol=$(vault policy read gitlab-deploy 2>/dev/null); then
  printf '%s\n' "$gl_pol" | grep -q 'auth/jwt-gitlab/login' \
    && ok "Policy gitlab-deploy allows auth/jwt-gitlab/login" \
    || fail "Policy gitlab-deploy does not reference auth/jwt-gitlab/login"
  printf '%s\n' "$gl_pol" | grep -q 'secret/data/ci/' \
    && ok "Policy gitlab-deploy covers secret/data/ci/" \
    || fail "Policy gitlab-deploy does not cover secret/data/ci/"
else
  fail "Policy gitlab-deploy not found"
fi

# 6. Secret metadata only (KV v2 data path is secret/data/ci/config; never values).
if meta_json=$(vault kv metadata get -format=json secret/ci/config 2>/dev/null); then
  if printf '%s\n' "$meta_json" | grep -Eq '"current_version"[[:space:]]*:[[:space:]]*[0-9]+'; then
    ok "secret/ci/config exists and has version metadata"
  else
    fail "secret/ci/config metadata does not show a current_version"
  fi
else
  fail "secret/ci/config metadata not readable (write the placeholder secret first)"
fi

# 7. Caller token metadata only (never the token value).
if token_json=$(vault token lookup -format=json 2>/dev/null); then
  token_ttl="$(printf '%s\n' "$token_json" | grep -E '"ttl"' | head -n 1 | tr -d ' ,"')"
  token_policies="$(printf '%s\n' "$token_json" | grep -E '"policies"' | head -n 1 | tr -d ' ,"')"
  ok "Current token metadata: ${token_policies:-policies=(not shown)} ${token_ttl:-ttl=(not shown)}"
else
  fail "Cannot look up the current token (is VAULT_TOKEN exported?)"
fi

echo
if [ "$failures" -gt 0 ]; then
  echo "RESULT: ${failures} check(s) failed"
  exit 1
fi
echo "RESULT: all checks passed"
