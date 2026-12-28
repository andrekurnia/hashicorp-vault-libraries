# OIDC auth method — basic walkthrough (dev-server setup; browser login needs a real IdP)

Ordered, copy-paste walkthrough for the `auth/oidc/` folder. Run every block from the `auth/oidc/`
folder of this repository (`cd auth/oidc`) with the `vault` CLI on `PATH`.

- **Part 1** runs entirely against a throwaway **in-memory dev server** (`vault server -dev`,
  in-memory, local development only) and needs **no identity provider**: mount enable, TTL tuning,
  policy, role, external identity-group mapping and read-backs all work offline.
- **Part 2** (writing the real OIDC config and logging in through the browser) **needs an OIDC
  provider you control** and **cannot be completed on a throwaway dev server** with placeholder
  values: Vault fetches the discovery document when the config is written, and a human must
  authenticate at the provider.

## Part 1 — runs on a dev server without an IdP

### 1. Start the dev server and point the CLI at it

```bash
# Terminal 1: in-memory dev server. DEV MODE ONLY: unsealed, in-memory storage.
vault server -dev -dev-root-token-id="<ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

```bash
# Terminal 2: operator environment for the setup commands.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status
```

Expected: `Sealed false`, `Storage type inmem`.

### 2. Enable and tune the OIDC auth mount

```bash
# Enable the JWT/OIDC plugin as the "oidc" mount, with explicit mount-wide token TTL bounds.
vault auth enable oidc
vault auth tune -default-lease-ttl=30m -max-lease-ttl=4h oidc/

vault auth list -detailed | awk 'NR<=2 || /^oidc\//'
```

Expected: `oidc/` listed with type `oidc` (or `jwt`), `default_lease_ttl` `30m0s` (1800s) and
`max_lease_ttl` `4h0m0s` (14400s), matching the role's `token_ttl` / `token_max_ttl`.

### 3. KV v2 mount, one placeholder secret and the policies

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/app/config endpoint="https://<APP_ENDPOINT>" mode="readonly"

# oidc-readonly-app  - read-only human policy attached to tokens issued after OIDC login
# oidc-login-helper  - optional helper for internal tooling that pre-fetches the login URL
vault policy write oidc-readonly-app policies/oidc-readonly-app.hcl
vault policy write oidc-login-helper policies/oidc-login-helper.hcl

vault policy list
```

### 4. Write the offline config stub (no discovery URL yet)

A full `auth/oidc/config` write with `oidc_discovery_url` makes Vault fetch the provider's
discovery document immediately, so it cannot succeed with a placeholder URL. For the offline part
write only `default_role`, which is stored without any network call:

```bash
vault write auth/oidc/config default_role="human-readonly"

# Read back ONLY the named non-sensitive fields. Never print the whole response: whether
# oidc_client_secret is masked or returned in clear text differs by Vault version.
vault read -format=json auth/oidc/config \
  | grep -E '"(oidc_discovery_url|oidc_client_id|bound_issuer|default_role)"'
```

Expected: `"default_role": "human-readonly"`, `"oidc_discovery_url": ""`, `"bound_issuer": ""`.

### 5. Create role `human-readonly`

```bash
# Same payload as config/oidc-role-human-readonly.json, sent as JSON on stdin.
vault write auth/oidc/role/human-readonly - < config/oidc-role-human-readonly.json

vault read -format=json auth/oidc/role/human-readonly \
  | grep -E '"(role_type|user_claim|groups_claim|oidc_scopes|allowed_redirect_uris|bound_claims|token_policies|token_ttl|token_max_ttl|token_type)"'
```

Expected role fields: `role_type oidc`, `user_claim sub`, `groups_claim groups`,
`oidc_scopes [profile email groups]`, `allowed_redirect_uris` with the localhost CLI callback and
the Vault UI callback, `token_policies [oidc-readonly-app]`, `token_ttl 30m` (1800),
`token_max_ttl 4h` (14400), `token_type service`.

### 6. Map an IdP group name to a Vault policy (external identity group)

`groups_claim` turns each group in the ID token into an external Identity group named after the
IdP group. Policies are attached by creating an external group with the **same name** in advance:

```bash
# When the IdP groups claim contains "vault-readonly", the login links the user to this group
# and the oidc-readonly-app policy is added to the issued token.
vault write identity/group name="vault-readonly" type="external" policies="oidc-readonly-app"

vault read -format=json identity/group/name/vault-readonly \
  | grep -E '"(name|type|policies)"'
```

Expected: `"name": "vault-readonly"`, `"type": "external"`, `"policies": ["oidc-readonly-app"]`.

### 7. Verify (offline part)

```bash
bash verify.sh
```

Expected: every check prints `[OK]`; the config check shows `default_role` and empty OIDC
credentials. See [`../../verify.sh`](../../verify.sh) for each read-only check.

## Part 2 — needs a real OIDC provider (cannot be completed on a throwaway dev server)

Everything below requires an OIDC identity provider **you control** and a confidential client
registered there with the redirect URIs from the role
(`http://localhost:8250/oidc/callback` for the CLI,
`https://<VAULT_HOST>/ui/vault/auth/oidc/oidc/callback` for the UI). Placeholder values cannot
complete a browser login, and the config write fails if the Vault server cannot reach the
discovery URL. Do not run this against a production Vault from a dev workstation; use a Vault
instance you own.

### 8. Write the full OIDC config

Option A — JSON payload from [`config/oidc-auth-config.json`](../../config/oidc-auth-config.json)
with the placeholders replaced by your provider's values:

```bash
vault write auth/oidc/config - < config/oidc-auth-config.json
```

Option B — CLI flags, with the client secret passed through an environment variable read from your
secrets manager so it is not typed into shell history:

```bash
# <CLIENT_SECRET> stands for the real secret retrieved from your secrets manager at run time.
export OIDC_CLIENT_SECRET="<CLIENT_SECRET>"
vault write auth/oidc/config \
  oidc_discovery_url="<OIDC_DISCOVERY_URL>" \
  oidc_client_id="<CLIENT_ID>" \
  oidc_client_secret="$OIDC_CLIENT_SECRET" \
  bound_issuer="<OIDC_DISCOVERY_URL>" \
  default_role="human-readonly"
unset OIDC_CLIENT_SECRET

# Safe-field read-back again (never the client secret).
vault read -format=json auth/oidc/config \
  | grep -E '"(oidc_discovery_url|oidc_client_id|bound_issuer|default_role)"'
```

Expected: the write succeeds only if Vault reached the discovery URL; the read-back shows your
issuer URL in `oidc_discovery_url` and `bound_issuer`, and `default_role` still
`human-readonly`. `<OIDC_DISCOVERY_URL>` is the issuer base URL without the
`/.well-known/openid-configuration` suffix (for example a realm URL on Keycloak or your tenant URL
on another provider).

### 9. Log in through the browser

```bash
# CLI starts a listener on http://localhost:8250/oidc/callback and opens (or prints) the
# provider's authorize URL. Complete the login at the provider with your own account.
vault login -method=oidc role=human-readonly

# Headless host: print the URL only and open it on a machine that can reach the provider.
# vault login -method=oidc role=human-readonly skip_browser=true

# Hide the token in terminal output while still storing it in the token helper:
# vault login -method=oidc role=human-readonly -no-print

# Non-default listener port: register http://localhost:<port>/oidc/callback on BOTH sides first.
# vault login -method=oidc role=human-readonly port=8400
```

Expected: the terminal prints `Complete the login via your OIDC provider. Launching browser to:`
followed by the authorize URL; after you authenticate, the provider redirects to
`http://localhost:8250/oidc/callback?...` and the CLI prints `Success! You are now authenticated.`
with `token_policies` containing `oidc-readonly-app` and `default`.

API flow (no CLI): `POST auth/oidc/oidc/auth_url` with `role` and `redirect_uri` returns
`auth_url`; after the provider redirects to `redirect_uri` with `state`, `nonce` and `code`, call
`GET auth/oidc/oidc/callback?state=<STATE>&nonce=<NONCE>&code=<CODE>` to receive the token.

### 10. Use the issued token and confirm the boundary

```bash
# Metadata only: policies, TTL and the callback path that minted the token.
vault token lookup | grep -E 'policies|ttl|display_name|path'

# Read the one secret the policy allows.
vault kv get secret/app/config

# Confirm the boundary: no write access.
vault kv put secret/app/config mode="other" || echo "write denied as expected"
```

Expected: `policies` contains `oidc-readonly-app` and `default`; `ttl` at most `4h`; the read
succeeds; the write prints `permission denied` followed by `write denied as expected`.

## Verify

```bash
bash verify.sh
```

See [`../../verify.sh`](../../verify.sh) for each read-only check (mount, policies, safe config
fields, role fields, external group, KV metadata, token metadata, capability probes).

## Rotate / revoke / tear down

Client-secret rotation, role replacement, token revocation by path or accessor, lease revocation,
removing the external group and `vault auth disable oidc/` are in
[`../../rotate-revoke.md`](../../rotate-revoke.md). Short version for the dev-server state:

```bash
# Revoke tokens minted through this mount (check the exact path with `vault token lookup`).
vault token revoke -mode=path "auth/oidc/oidc/callback"

# Remove mappings, role, policies and the mount (disabling revokes every token it issued).
vault delete identity/group/name/vault-readonly
vault delete auth/oidc/role/human-readonly
vault policy delete oidc-readonly-app
vault policy delete oidc-login-helper
vault auth disable oidc/
```

## What just happened

- Part 1 built the full authorization skeleton without any IdP: the `oidc` mount is tuned so
  every token defaults to `30m` and can never outlive `4h`; the `human-readonly` role can only
  issue tokens through the browser callback to the two registered redirect URIs, carrying
  `oidc-readonly-app`; and the external identity group `vault-readonly` maps the IdP group of the
  same name to the same read-only policy.
- In Part 2 the human never types a Vault password: the provider authenticates them (with the
  MFA you configured there), Vault verifies the signed ID token against the discovery JWKS and
  `bound_issuer`, reads `sub` as the entity alias and `groups` as external group aliases, and
  issues a `service` token valid for `30m`, renewable up to `4h`.
- Blast radius: a leaked token reads one KV secret (`secret/data/app/config`) and its own token
  metadata for at most 4 hours. Offboarding happens in the IdP: remove the user from the
  `vault-readonly` group (or delete the external group in Vault) and the next login no longer
  carries the mapped policy; revoke live tokens by accessor or disable the mount.
- The client secret is the only long-lived Vault-side credential in the flow; it is rotated at the
  provider and re-written to `auth/oidc/config` (see [`../../rotate-revoke.md`](../../rotate-revoke.md)).
