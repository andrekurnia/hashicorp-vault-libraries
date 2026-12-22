# auth/github — basic walkthrough (team and user policy maps on a dev server)

The operator steps run against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.

Two parts need a real GitHub organization you own:

- **Step 4 (config write):** by default Vault looks up the numeric `organization_id` of
  `organization` through the GitHub API, which fails for a placeholder name. Supplying the numeric
  `organization_id` yourself (found in `https://api.github.com/orgs/<GITHUB_ORG>` under `"id"`)
  skips that lookup, so the config write succeeds with values from your real org.
- **Step 6 (login):** a GitHub login only succeeds when the personal access token (PAT) belongs to
  a member of the configured organization and has the `read:org` scope, and Vault can reach the
  GitHub API. Never paste a real PAT into shared files or shell history you do not control.

Run every command from this directory (`auth/github/examples/basic/`) so the relative paths resolve.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`).
- `jq` optional (used for parsing in a few spots).
- For Step 4: your GitHub organization name (`<GITHUB_ORG>`) and its numeric ID (`<GITHUB_ORG_ID>`).
- For Step 6: a GitHub user account that is a member of that organization and a PAT (classic or
  fine-grained) with `read:org` scope, plus network access from Vault to `https://api.github.com/`
  (or your GitHub Enterprise Server API base URL).
- A free local port `8200`. Clear any existing Vault environment first:
  ```bash
  unset VAULT_ADDR VAULT_TOKEN
  ```

## Step 1 — start the in-memory dev server

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Copy the `Root Token:` value printed by the server and export it **only** in your working shell:

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"      # the dev root token printed by the server
export ROOT_TOKEN="$VAULT_TOKEN"
vault status                           # Sealed: false, Storage: inmem
```

## Step 2 — write the policies

```bash
vault policy write github-login ../../policies/github-login.hcl
vault policy write github-admin ../../policies/github-admin.hcl
vault policy list
vault policy read github-login
```

## Step 3 — enable the auth method and set mount TTLs

```bash
vault auth enable github
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h github/
vault auth list -detailed
vault read sys/auth/github/tune            # default_lease_ttl 1h, max_lease_ttl 4h
```

## Step 4 — configure the organization

Replace `<GITHUB_ORG>` with your organization's login name and `<GITHUB_ORG_ID>` with its numeric
ID (digits only, no quotes — it is an integer field). Without `organization_id`, Vault fetches it
from the GitHub API during this write, which is why a placeholder organization name alone fails.

```bash
vault write auth/github/config \
  organization="<GITHUB_ORG>" \
  organization_id=<GITHUB_ORG_ID> \
  token_policies="github-login" \
  token_ttl=1h \
  token_max_ttl=4h
```

- `token_policies` here applies to **all** tokens issued by this mount, in addition to policies
  from the team/user maps. `github-login` grants only the login endpoint.
- `token_ttl=1h` and `token_max_ttl=4h` cap every token from this mount.
- For GitHub Enterprise Server add `base_url="https://<GITHUB_HOSTNAME>/api/v3/"`; the default is
  `https://api.github.com/`. Enterprise Server also requires `organization_id` because Vault cannot
  discover it from the public API.

The same payload as JSON (without `organization_id`, which is an integer):
[`../../config/config-payload.json`](../../config/config-payload.json).

Confirm the non-secret fields:

```bash
vault read -format=json auth/github/config | grep -E '"(organization|organization_id|base_url|token_ttl|token_max_ttl)"'
```

## Step 5 — map a team and a user to policies

Team names must be the **slugified** team name (lowercase, spaces replaced by hyphens), as it
appears in GitHub. `value` is a comma-separated list of Vault policies.

```bash
vault write auth/github/map/teams/dev value="github-login"
vault write auth/github/map/users/<GITHUB_USER> value="github-login"

vault read auth/github/map/teams/dev          # value: github-login
vault read auth/github/map/users/<GITHUB_USER>
vault list auth/github/map/teams              # keys: [dev]
vault list auth/github/map/users              # keys: [<GITHUB_USER>]
```

User policies are applied **in addition to** team policies. To give the team a workload policy as
well, write both: `value="github-login,app-read-config"`. JSON payloads:
[`../../config/team-dev-map.json`](../../config/team-dev-map.json) and
[`../../config/user-map.json`](../../config/user-map.json).

## Step 6 — log in with a GitHub PAT (requires a real GitHub org and PAT)

The PAT must belong to a user in the configured organization and carry the `read:org` scope.
`vault login -method=github` prompts for the token without echoing it:

```bash
# Unset VAULT_TOKEN first: the env var takes precedence over the token stored by `vault login`.
unset VAULT_TOKEN

vault login -method=github
# paste the PAT at the "GitHub Personal Access Token (will be hidden):" prompt
```

Non-interactive equivalent (the token may end up in shell history; clear it afterwards):

```bash
vault login -method=github token="<GITHUB_PAT>"
```

Or pass the PAT through the helper's environment variable:

```bash
export VAULT_AUTH_GITHUB_TOKEN="<GITHUB_PAT>"
vault login -method=github
unset VAULT_AUTH_GITHUB_TOKEN
```

After a successful login:

```bash
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"'
# policies includes "default", "github-login" (from config) and any map policies; ttl about 1h
```

If your organization enforces SAML SSO, the PAT must be authorized for the organization (or the
user's SSO session active); otherwise GitHub reports only the public organization membership and the
token gets just the `default` policy. For more helper options run `vault auth help github`.

## Step 7 — verify

Return to the operator token and run the read-only checks in
[`../../verify.sh`](../../verify.sh):

```bash
export VAULT_TOKEN="$ROOT_TOKEN"
bash ../../verify.sh
```

## Step 8 — rotate / revoke / tear down

All rotation, revocation and teardown commands (rotate the PAT, revoke tokens, remove team/user
mappings, disable the mount, delete policies) are in [`../../rotate-revoke.md`](../../rotate-revoke.md).
On the dev server, stopping the process with `Ctrl+C` discards everything because storage is in
memory.

## What just happened (why it is designed this way)

- **The PAT is the credential.** Vault calls the GitHub API with the presented token to learn who
  the user is and which teams they belong to, then looks up `map/teams/<slug>` and
  `map/users/<username>` to build the policy list. There is no per-role object like in the cloud
  auth methods; access is controlled entirely by the organization in the config and the maps.
- **`token_policies` on the config is a floor, maps add to it.** Every token gets the config's
  policies (here `github-login`, which only allows logging in) plus team and user map policies.
- **Short TTLs:** token `token_ttl=1h`, `token_max_ttl=4h`, mount ceiling 1h/4h.
- **Legacy design caveat:** this method relies on a long-lived GitHub PAT. Any valid token with
  `read:org` for a user in the organization can log in, so a stolen PAT lets an attacker log in as
  that user. It has no OAuth browser flow and is not suitable for CI pipelines — prefer OIDC/JWT
  based auth for modern use (see [`../jwt/README.md`](../../../jwt/README.md) and
  [`../oidc/README.md`](../../../oidc/README.md)).
- **Least privilege:** map the smallest team or individual user to the narrowest policy list; do
  not map the `default` key or a company-wide team to admin policies.
