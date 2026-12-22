# GitHub auth method — log in to Vault with a GitHub personal access token and team/user maps

- **Vault edition:** Vault Community Edition (OSS). Everything in this folder uses only OSS features; no paid edition is required.
- **Minimum Vault version:** Vault 1.15+ for the CLI commands shown here (`vault login -method=github`, `vault auth tune`, map writes). The GitHub auth method itself is much older (Vault 0.6 era); the `organization_id` configuration field and the non-deprecated `token_policies` / `token_ttl` / `token_max_ttl` role fields on the mount config are the modern behaviour assumed here, so use 1.15+ as the baseline.

## What it is

The GitHub auth method lets a human (or script) exchange a **GitHub personal access token (PAT)**
for a Vault token. Vault calls the GitHub API with the presented PAT to identify the user and their
organization/team memberships in the configured organization, then looks up the policy list in the
team and user maps (`auth/github/map/teams/<team>` and `auth/github/map/users/<user>`) and mints a
Vault token. There is no role object: access is controlled by the organization configured on the
mount plus the team and user identity mappings.

This method is **legacy and PAT-based**: it has no OAuth browser workflow, every login requires a
long-lived GitHub token, and any valid GitHub token with `read:org` scope that belongs to a user in
the configured organization can log in. It is not suitable for CI pipelines; prefer OIDC/JWT-based
authentication for modern use.

## When to use it / When NOT to use it

**Use it when:**

- You need a quick, low-friction human login to a lab or internal Vault for members of a GitHub
  organization, driven by GitHub team membership (`map/teams/<team>`).
- You are learning how external auth methods map external identities to policies and want a
  minimal example with no cloud account (GitHub org only).
- You have a legacy GitHub Enterprise Server (GHE) environment that already issues PATs and you
  need Vault logins tied to GHE teams, with `base_url` and `organization_id` set.

**Do NOT use it when:**

- You need authentication for CI/CD or automation — prefer [`../jwt/README.md`](../jwt/README.md)
  with GitHub Actions OIDC, or [`../approle/README.md`](../approle/README.md) for non-OIDC pipelines.
  See [`../../integrations/cicd/README.md`](../../integrations/cicd/README.md) and
  [`../../use-cases/mid/M1.6-github-actions-oidc-aws-creds.md`](../../use-cases/mid/M1.6-github-actions-oidc-aws-creds.md).
- You need interactive human login with an SSO browser flow — use [`../oidc/README.md`](../oidc/README.md)
  (see [`../../use-cases/common/C1.4-oidc-human-login-readonly.md`](../../use-cases/common/C1.4-oidc-human-login-readonly.md)).
- You want to authenticate with SSH keys or device flow — not supported by this method.
- Your organization requires short-lived, per-session credentials for humans — a PAT is
  long-lived and can be replayed; OIDC or LDAP is a better fit.

## How it works

1. **Login request:** the client sends a GitHub PAT to `POST auth/github/login` (or the CLI prompts
   for it with `vault login -method=github`).
2. **GitHub lookup:** Vault calls the GitHub API (default `https://api.github.com/`, overridable
   with `base_url` for GHE) using the presented PAT to identify the user and their membership in
   the configured `organization` and its teams.
3. **Map lookup:** Vault reads `auth/github/map/teams/<team-slug>` for each team and
   `auth/github/map/users/<username>` for the user. Each `value` is a comma-separated policy list;
   user policies are added on top of team policies.
4. **Token issuance:** the token receives the config's `token_policies` (applied to every token),
   plus all matched map policies, plus `default`, with the config's `token_ttl` (1h) and
   `token_max_ttl` (4h). A user with no matching maps still logs in but only gets the config
   policies and `default`.

```
 GitHub organization                          Vault (auth/github/)               GitHub API / GHE
 ┌─────────────────────┐   PAT            ┌─────────────────────────────┐      ┌────────────────────┐
 │ user in org         │ ───────────────▶ │ POST auth/github/login      │ ───▶ │ validate PAT,       │
 │ teams: dev, ops     │                  │ 1. identify user + org/teams│ ◀─── │ org + team lookup   │
 └─────────────────────┘                  │ 2. read map/teams/<slug>    │      └────────────────────┘
                                          │    read map/users/<user>    │
                                          │ 3. policies = default +     │
                                          │    config token_policies +  │
                                          │    map policies             │
                                          │ 4. issue token 1h / 4h      │
                                          └─────────────┬───────────────┘
                                                        ▼
                                          Vault token (policies: default, github-login, app-read-config)
```

| Piece | Purpose |
| --- | --- |
| `auth/github/config` | `organization` (required), `organization_id` (numeric, required for GHE, optional on github.com), `base_url`, `token_policies`, `token_ttl`, `token_max_ttl`. |
| `auth/github/map/teams/<team-slug>` | Policy list for members of a team (slugified team name), e.g. `value="github-login,app-read-config"`. |
| `auth/github/map/users/<username>` | Policy list for a specific user, applied in addition to team policies. |
| `auth/github/login` | Login endpoint that accepts the PAT. |

## Prerequisites

- **Vault edition:** any OSS Vault server, version 1.15+.
- **Dev server enough?** For Steps 1–3 and 5–8 of the walkthrough, yes: `vault server -dev`
  (in-memory, local development only) is enough to write policies, enable and tune the mount,
  write the config (with values from your real org), write and read map entries, and run the
  verification script.
- **For the config write (Step 4):** Vault normally looks up the numeric organization ID of
  `organization` through the GitHub API, which fails for a placeholder organization name. Supply the
  numeric `organization_id` yourself (from `https://api.github.com/orgs/<GITHUB_ORG>`, field `"id"`)
  to skip that lookup; this is mandatory for GitHub Enterprise Server.
- **For a successful login (Step 6):** a GitHub account that is a member of the configured
  organization, a PAT with the `read:org` scope authorized for the organization's SSO if enforced,
  network access from Vault to the GitHub API, and the `vault` CLI 1.15+.
- **Do not** run the login step against a real GitHub organization you do not own.

## Step-by-step walkthrough

The full copy-paste walkthrough is in [`examples/basic/README.md`](examples/basic/README.md). In
short:

1. Start an in-memory dev server (`vault server -dev -dev-listen-address="127.0.0.1:8200"`), export
   `VAULT_ADDR`, `VAULT_TOKEN="<ROOT_TOKEN>"` and keep the root token in `ROOT_TOKEN`.
2. Write the policies `github-login` (login only) and `github-admin` (manage config and maps) from
   [`policies/`](policies/).
3. Enable and tune the mount with explicit TTLs: `vault auth enable github` then
   `vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h github/`.
4. Configure the organization:

   ```bash
   vault write auth/github/config \
     organization="<GITHUB_ORG>" \
     organization_id=<GITHUB_ORG_ID> \
     token_policies="github-login" \
     token_ttl=1h \
     token_max_ttl=4h
   ```

   Add `base_url="https://<GITHUB_HOSTNAME>/api/v3/"` for GitHub Enterprise Server.
5. Map a team and a user (the team name is the slugified GitHub team name):

   ```bash
   vault write auth/github/map/teams/dev value="github-login"
   vault write auth/github/map/users/<GITHUB_USER> value="github-login"
   ```

6. Unset `VAULT_TOKEN` first (the environment variable takes precedence over the token stored by
   `vault login`), then log in with the PAT when the PAT belongs to a user in that organization:

   ```bash
   unset VAULT_TOKEN
   vault login -method=github                 # prompts for the PAT, hidden input
   # or non-interactive: vault login -method=github token="<GITHUB_PAT>"
   ```

7. Re-export the operator token (`export VAULT_TOKEN="$ROOT_TOKEN"`), run the read-only
   [`verify.sh`](verify.sh), then follow [`rotate-revoke.md`](rotate-revoke.md).

Config payloads are in [`config/config-payload.json`](config/config-payload.json),
[`config/team-dev-map.json`](config/team-dev-map.json) and
[`config/user-map.json`](config/user-map.json).

## Verification

Run the read-only script from this folder with `VAULT_ADDR` and `VAULT_TOKEN` set to the operator
token (the dev root token in the example):

```bash
bash verify.sh
```

It never prints secret values. It reports `[OK]` / `[FAIL]` / `[SKIP]` lines for:

- Vault status (initialized, sealed, version, HA mode);
- presence of the `github-login` and `github-admin` policies;
- the `github/` auth mount and its tune (default and max lease TTLs);
- selected non-secret config fields (`organization`, `organization_id`, `base_url`, token TTLs);
- the team mapping for `dev` and the list of user mapping names;
- the current token's lookup metadata and capability probes for `auth/github/login` and
  `auth/github/config`.

It ends with `All auth/github checks completed.` Sections whose data has not been written yet
report `[SKIP]` instead of failing.

Manual spot checks:

```bash
vault read auth/github/config               # organization, organization_id, token_ttl 1h, token_max_ttl 4h
vault read auth/github/map/teams/dev        # value: github-login
vault list auth/github/map/users
vault read sys/auth/github/tune             # default_lease_ttl 1h, max_lease_ttl 4h
```

## Rotation and revocation

All commands are in [`rotate-revoke.md`](rotate-revoke.md):

- **Revoke tokens:** `vault token revoke -prefix "auth/github/login"` (or by accessor from
  `vault list -format=json auth/token/accessors`).
- **Rotate the PAT:** it is not stored in Vault; create a replacement PAT in GitHub, switch scripts
  to it, revoke the old PAT in GitHub, and revoke any tokens you suspect were issued with the old one.
- **Change the organization/config:** rewrite `auth/github/config` in place; there is no documented
  delete endpoint, so disable the mount to clear it.
- **Remove mappings:** `vault delete auth/github/map/teams/dev`,
  `vault delete auth/github/map/users/<GITHUB_USER>`, or overwrite with `value=""`.
- **Remove the mount:** `vault auth disable github/`, then
  `vault policy delete github-login github-admin`.
- **Tear down the dev server:** `Ctrl+C` in Terminal 1, then
  `unset VAULT_ADDR VAULT_TOKEN ROOT_TOKEN VAULT_AUTH_GITHUB_TOKEN` and `rm -f ~/.vault-token`.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault write auth/github/config organization="<GITHUB_ORG>"` fails and mentions fetching the organization ID | Vault looked up `organization` through the GitHub API and the placeholder (or wrong name) is not a real org | Use your real org login name and add the numeric `organization_id=<GITHUB_ORG_ID>` from `https://api.github.com/orgs/<GITHUB_ORG>` (`"id"`); this also skips the API lookup. |
| Config write against GitHub Enterprise Server fails | `base_url` not set, or `organization_id` missing (GHE cannot be discovered through the public API) | Add `base_url="https://<GITHUB_HOSTNAME>/api/v3/"` and the numeric `organization_id`. |
| Login fails with a token/authentication error | PAT is invalid, expired, or lacks the `read:org` scope | Create a PAT with `read:org` for a user in the configured organization; check `vault auth help github`. |
| Login succeeds but the token only has the `default` policy (no map policies) | No matching team/user mapping, the team name was not slugified, or PAT is not authorized for an SSO-enforced organization | Write `vault write auth/github/map/teams/<slug> value="github-login"` or the user map; authorise the PAT for the org SSO; verify with `vault list auth/github/map/teams`. |
| `vault write auth/github/map/teams/<name>` succeeds but logins do not pick it up | Team name written as display name (`Dev Team`) instead of the slug (`dev-team`) | Rewrite the mapping with the slugified name. |
| `vault read auth/github/config` has no data or login fails with "not configured" | Config was never written, or the mount was re-enabled after a reset | Write `auth/github/config` again with the real organization values. |
| `vault login -method=github` succeeds but later commands still use the root token | `VAULT_TOKEN` is still exported and takes precedence over the token helper | `unset VAULT_TOKEN` before logging in; re-export `export VAULT_TOKEN="$ROOT_TOKEN"` to return to the operator token. |
| Cannot delete the config with `vault delete auth/github/config` | No delete endpoint is documented for the config | Disable and re-enable the mount (`vault auth disable github/`, `vault auth enable github`). |
| Permission denied on `auth/github/map/teams` or `auth/github/config` | Token lacks `github-admin` or `github-login` policy | Use the operator token with `github-admin`; workload tokens should carry only `github-login` plus read policies. |

## Security notes

- **PATs are long-lived bearer credentials.** Anyone who obtains a valid GitHub token with
  `read:org` for a member of the configured organization can log in to Vault as that user. Protect
  PATs like passwords; prefer fine-grained tokens with the minimum scopes (`read:org` only) and a
  short expiry.
- **No OAuth workflow.** Unlike [`../oidc/README.md`](../oidc/README.md), there is no interactive
  consent flow and no short-lived identity assertion; this is why the method is considered legacy
  for human login and unsuitable for CI.
- **SSO-enforced organizations:** a PAT must be authorized for the organization's SSO; an
  unauthorized PAT sees only public org membership and gets just the config's `token_policies` plus
  `default`. Do not rely on map policies for unauthorized PATs.
- **Least privilege and default deny:** `github-login` grants only `create`/`update` on
  `auth/github/login`; workload policies go into team/user map `value` lists. Keep `github-admin`
  for operators only and never map it to a team or user.
- **Short TTLs everywhere:** mount `default_lease_ttl=1h` / `max_lease_ttl=4h`, config
  `token_ttl=1h` / `token_max_ttl=4h`. Map only the narrowest teams/users needed.
- **Prefer OIDC/JWT for pipelines and modern human login:** see [`../jwt/README.md`](../jwt/README.md),
  [`../oidc/README.md`](../oidc/README.md) and
  [`../../use-cases/mid/M1.9-auth-migration-userpass-to-oidc.md`](../../use-cases/mid/M1.9-auth-migration-userpass-to-oidc.md)
  for migration guidance.
- **TLS:** always talk to Vault over TLS in real deployments; the dev server example is plain HTTP
  and in-memory only.
- **Audit:** enable an audit device so login attempts and token issuance are recorded; see
  [`../../operations/audit/README.md`](../../operations/audit/README.md). Harden the server per
  [`../../operations/hardening/README.md`](../../operations/hardening/README.md).
- **Never print or commit** PATs or issued tokens. `verify.sh` and the commands in this folder only
  read metadata and non-secret fields.

## Related

- [`examples/basic/README.md`](examples/basic/README.md) — full copy-paste walkthrough on a dev
  server, with the GitHub-dependent steps clearly marked.
- [`verify.sh`](verify.sh) — read-only verification script.
- [`rotate-revoke.md`](rotate-revoke.md) — rotation, revocation and teardown commands.
- [`policies/github-login.hcl`](policies/github-login.hcl) and
  [`policies/github-admin.hcl`](policies/github-admin.hcl) — least-privilege policies.
- [`config/config-payload.json`](config/config-payload.json),
  [`config/team-dev-map.json`](config/team-dev-map.json) and
  [`config/user-map.json`](config/user-map.json) — JSON payload equivalents.
- Preferred modern alternatives: [`../jwt/README.md`](../jwt/README.md),
  [`../oidc/README.md`](../oidc/README.md), [`../approle/README.md`](../approle/README.md),
  [`../kubernetes/README.md`](../kubernetes/README.md), [`../ldap/README.md`](../ldap/README.md),
  [`../userpass/README.md`](../userpass/README.md).
- Other cloud identity methods: [`../aws/README.md`](../aws/README.md),
  [`../gcp/README.md`](../gcp/README.md), [`../azure/README.md`](../azure/README.md),
  [`../cert/README.md`](../cert/README.md).
- [`../../integrations/cicd/README.md`](../../integrations/cicd/README.md) and
  [`../../use-cases/mid/M1.6-github-actions-oidc-aws-creds.md`](../../use-cases/mid/M1.6-github-actions-oidc-aws-creds.md)
  — CI/CD patterns that avoid long-lived PATs.
- [`../../use-cases/common/C1.4-oidc-human-login-readonly.md`](../../use-cases/common/C1.4-oidc-human-login-readonly.md),
  [`../../use-cases/common/C1.14-lease-renew-revoke-basics.md`](../../use-cases/common/C1.14-lease-renew-revoke-basics.md)
  and [`../../use-cases/common/C1.15-token-policy-troubleshooting.md`](../../use-cases/common/C1.15-token-policy-troubleshooting.md)
  — human login, lease lifecycle and token/policy troubleshooting.
- [`../../secrets/identity/README.md`](../../secrets/identity/README.md),
  [`../../vault-core/README.md`](../../vault-core/README.md),
  [`../../integrations/vault-agent/README.md`](../../integrations/vault-agent/README.md),
  [`../../operations/audit/README.md`](../../operations/audit/README.md) and
  [`../../operations/hardening/README.md`](../../operations/hardening/README.md).
