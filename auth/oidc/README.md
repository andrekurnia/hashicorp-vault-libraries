# OIDC auth method — human login through an OIDC identity provider

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ for the CLI behaviour and API field names
shown. The OIDC auth method (the `oidc` mount of the JWT/OIDC plugin) has shipped since Vault
0.11.1; everything here is provider-neutral and tested against the Vault 1.15+ shape.

## What it is

The **OIDC auth method** lets a person log in to Vault with the account they already have in an
identity provider (Keycloak, Microsoft Entra ID, Okta, or any OpenID Connect 1.0 compliant
provider) and receive a short-lived Vault token. No Vault password is created or stored: the
identity provider authenticates the human (including whatever MFA the provider enforces) and Vault
exchanges the provider's authorization code for an ID token, validates it, and issues a Vault token
whose policies come from the role and from the user's group membership.

Vault uses the JWT/OIDC plugin. `vault auth enable oidc` mounts the same plugin that
[`auth/jwt/`](../jwt/README.md) mounts as `jwt`: `jwt` is normally used for machine JWTs,
`oidc` for the browser login flow. When mounted at `auth/oidc/`, the browser endpoints live under
`auth/oidc/oidc/...` (`auth/oidc/oidc/auth_url`, `auth/oidc/oidc/callback`).

## When to use it / When NOT to use it

**Use it when:**

- Humans need interactive Vault access (CLI or UI) and your organisation already has a central
  identity provider that handles single sign-on, MFA and leaver offboarding.
- You want joiners, movers and leavers to be managed in the directory, not in Vault: removing a
  user from an IdP group removes their Vault policies at the next login.
- You want browser-based login with no long-lived Vault credentials on developer laptops beyond the
  short-lived token itself.

**Do NOT use it when:**

- A **machine** (CI job, service, container) needs Vault access: there is no browser, and OIDC
  roles reject the direct `auth/oidc/login` endpoint. Use [JWT auth](../jwt/README.md),
  [AppRole](../approle/README.md) or [Kubernetes auth](../kubernetes/README.md) instead.
- Your users only exist in LDAP/Active Directory and there is no OIDC layer in front of it: use the
  [LDAP auth method](../ldap/README.md) with directory credentials.
- You cannot register an OAuth client or redirect URIs with the provider, or Vault cannot reach the
  provider's discovery and token endpoints.
- You need local break-glass accounts with no external dependency: use [userpass](../userpass/README.md)
  or the token auth method.

## How it works

```
 Human ──► vault login -method=oidc role=human-readonly
   │
   │ 1. CLI starts a local callback listener on http://localhost:8250/oidc/callback
   │    and asks Vault for an authorization URL (POST auth/oidc/oidc/auth_url)
   ▼
 Vault auth/oidc/
   config: oidc_discovery_url, oidc_client_id, oidc_client_secret,
           bound_issuer, default_role            (mount-wide, one identity provider)
   role:   user_claim, groups_claim, oidc_scopes, allowed_redirect_uris,
           token_policies, token_ttl, token_max_ttl, token_type
   │
   │ 2. browser opens the IdP authorize URL (scopes: openid + role oidc_scopes)
   ▼
 OIDC provider ──(human authenticates, MFA, consent)──► redirect to
   http://localhost:8250/oidc/callback?code=<CODE>&state=<STATE>
   │
   │ 3. CLI forwards state/nonce/code to Vault: GET auth/oidc/oidc/callback
   ▼
 Vault: 4. exchanges the code at the provider token endpoint (client_id + client_secret)
        5. validates the ID token: signature via discovery JWKS, iss == bound_issuer,
           aud, exp, nonce; applies bound_claims if set
        6. user_claim -> Identity entity alias name
           groups_claim -> external Identity groups named after the IdP groups
        7. links any pre-created external groups (same name) that carry policies
        8. issues a Vault token: token_ttl 30m, cap token_max_ttl 4h, type service
           policies = role token_policies + matched identity-group policies + default
   │
   └─► human reads secret/data/app/config (policy oidc-readonly-app)
```

Config fields (`vault write auth/oidc/config`):

| Field | Meaning | Used here |
|---|---|---|
| `oidc_discovery_url` | Issuer base URL, **without** the `/.well-known/openid-configuration` suffix. Vault fetches the discovery document when the config is written. | `<OIDC_DISCOVERY_URL>` |
| `oidc_discovery_ca_pem` | Optional CA PEM used to validate TLS to the discovery URL; system roots are used when unset. | Only for a private CA. |
| `oidc_client_id` | OAuth client ID registered with the provider. | `<CLIENT_ID>` |
| `oidc_client_secret` | OAuth client secret registered with the provider. Write-only in practice — never echoed by the examples. | `<CLIENT_SECRET>` |
| `bound_issuer` | Exact value the ID token `iss` claim must equal. Pins Vault to your provider/tenant. | `<OIDC_DISCOVERY_URL>` (usually the issuer URL) |
| `default_role` | Role used when `vault login -method=oidc` omits `role=`. | `human-readonly` |

`oidc_scopes` is **not** a config field: scopes are set per **role**. `openid` is always requested;
add `profile`, `email` and your provider's groups scope on the role. `oidc_response_mode` (default
`query`) and `oidc_response_types` (default `code`) are optional config fields you rarely need to
change. `vault read auth/oidc/config`: treat the full read-back as sensitive (whether the client
secret is masked or returned differs by Vault version) and only ever print the named non-sensitive
fields.

Role fields (`vault write auth/oidc/role/<role>`):

| Field | Meaning | Value in `config/oidc-role-human-readonly.json` |
|---|---|---|
| `role_type` | `oidc` for the browser flow (default). `jwt` roles are for the direct login endpoint. | `oidc` |
| `user_claim` | Claim whose value names the Identity entity alias. Required. Must be a string claim. | `sub` |
| `groups_claim` | Claim that carries the list of group names; each name becomes an external Identity group alias. | `groups` (adjust to what your IdP emits) |
| `oidc_scopes` | Extra scopes requested for this role (`openid` is implicit). | `profile`, `email`, `groups` |
| `allowed_redirect_uris` | Exact list of callback URIs accepted as `redirect_uri`. Required. | `http://localhost:8250/oidc/callback` (CLI) and `https://<VAULT_HOST>/ui/vault/auth/oidc/oidc/callback` (UI) |
| `bound_claims` | Optional map of extra claim values that must match (e.g. an email domain or tenant ID). | Not set in the example. |
| `token_policies` | Policies attached to every token from this role. The API also accepts the **deprecated alias** `policies`; use `token_policies` everywhere. | `oidc-readonly-app` |
| `token_ttl` / `token_max_ttl` | Token lifetime and hard renewal cap. | `30m` / `4h` |
| `token_type` | `service` (renewable, inspectable) or `batch`. | `service` |

Reading the role back returns `token_policies` (and the legacy `policies`, `ttl`, `max_ttl`
aliases); both spellings refer to the same setting. Never enable `verbose_oidc_logging` in
production: it writes raw ID tokens and claims to the Vault server log.

## Prerequisites

- Vault OSS 1.15+ with the `vault` CLI on `PATH`; `jq` optional.
- **Dev server only, no IdP needed:** enabling the mount, tuning TTLs, writing policies, creating the
  role, the external identity-group mapping and reading back configuration/role all run on
  `vault server -dev` (in-memory, local development only). The full config write (with a real
  discovery URL) and the actual browser login need a real provider — see
  [`examples/basic/README.md`](examples/basic/README.md).
- **Real login needs an OIDC provider you control:** an application/client registration with a
  client ID and secret, and the redirect URIs registered on both sides:
  - CLI: `http://localhost:8250/oidc/callback` (or `http://localhost:<port>/oidc/callback` when
    you pass `port=<port>` to `vault login`),
  - UI: `https://<VAULT_HOST>/ui/vault/auth/oidc/oidc/callback` (mount `oidc`, plugin callback path
    `oidc/callback`).
- Network: the Vault server must reach the discovery URL, the JWKS and the token endpoint; the
  human's browser must reach the authorize endpoint.
- Files:
  - [`policies/oidc-readonly-app.hcl`](policies/oidc-readonly-app.hcl) — read-only human policy
    (one KV v2 secret + `auth/token/lookup-self`).
  - [`policies/oidc-login-helper.hcl`](policies/oidc-login-helper.hcl) — optional helper that lets
    an already-tokenized internal tool request an OIDC authorization URL.
  - [`config/oidc-auth-config.json`](config/oidc-auth-config.json) — full config payload
    (production-style; Vault fetches the discovery URL on write).
  - [`config/oidc-role-human-readonly.json`](config/oidc-role-human-readonly.json) — role
    `human-readonly`.

## Step-by-step walkthrough

Full ordered steps, with the exact output shapes, are in
[`examples/basic/README.md`](examples/basic/README.md). Summary:

1. Start the dev server, then enable and tune the mount (auth mount TTLs bound every token the
   method issues):

```bash
vault auth enable oidc
vault auth tune -default-lease-ttl=30m -max-lease-ttl=4h oidc/
```

2. Enable KV v2 at `secret/` (`-default-lease-ttl=1h -max-lease-ttl=24h`), write one placeholder
   at `secret/app/config`, and write the policies:

```bash
vault policy write oidc-readonly-app policies/oidc-readonly-app.hcl
vault policy write oidc-login-helper policies/oidc-login-helper.hcl
```

3. Write the mount-wide configuration. The full write (shown here) needs Vault to reach the
   provider; on a plain dev server write only `default_role` first (offline), as the walkthrough
   does:

```bash
vault write auth/oidc/config \
  oidc_discovery_url="<OIDC_DISCOVERY_URL>" \
  oidc_client_id="<CLIENT_ID>" \
  oidc_client_secret="<CLIENT_SECRET>" \
  bound_issuer="<OIDC_DISCOVERY_URL>" \
  default_role="human-readonly"
```

   Or from the JSON payload: `vault write auth/oidc/config - < config/oidc-auth-config.json`.

4. Create the role from [`config/oidc-role-human-readonly.json`](config/oidc-role-human-readonly.json)
   and map an IdP group name to the read-only policy with an external identity group:

```bash
vault write auth/oidc/role/human-readonly - < config/oidc-role-human-readonly.json
vault write identity/group name="vault-readonly" type="external" policies="oidc-readonly-app"
```

5. (Needs a real IdP) Log in through the browser:

```bash
# CLI opens (or prints) the provider's authorize URL and listens on localhost:8250.
vault login -method=oidc role=human-readonly
```

   The callback is `http://localhost:8250/oidc/callback`. Add `skip_browser=true` to only print
   the URL (headless hosts), `port=<port>` to change the listener port (register the matching
   redirect URI too), and `-no-print` to keep the token out of terminal output while it is still
   stored in the token helper. The API equivalents are `POST auth/oidc/oidc/auth_url` (returns
   `auth_url`) and `GET auth/oidc/oidc/callback?state=...&nonce=...&code=...` (returns the token).

6. Read the secret with the issued token and confirm the boundary:

```bash
vault token lookup | grep -E 'policies|ttl|display_name'
vault kv get secret/app/config
```

## Verification

Run the read-only check script and compare with the expected shapes:

```bash
bash verify.sh
```

Expected output shape:

- `[OK] oidc/ auth mount present` with `default_lease_ttl` `1800` and `max_lease_ttl` `14400`.
- `[OK] policy oidc-readonly-app exists`, `[OK] policy oidc-login-helper exists`.
- `[OK] auth/oidc/config is set` and only safe fields: `"oidc_discovery_url"` (empty after the
  offline stub, your issuer URL after the real write), `"oidc_client_id"`, `"bound_issuer"`,
  `"default_role": "human-readonly"`.
- `[OK] role human-readonly exists` with `"role_type": "oidc"`, `"user_claim": "sub"`,
  `"groups_claim": "groups"`, `"oidc_scopes": ["profile","email","groups"]`,
  `"allowed_redirect_uris"`, `"token_policies": ["oidc-readonly-app"]`, `"token_ttl": 1800`,
  `"token_max_ttl": 14400`.
- `[OK] external identity group vault-readonly exists` with `"type": "external"`,
  `"policies": ["oidc-readonly-app"]`.
- Metadata-only KV mount check, current token metadata, and capability probes for
  `secret/data/app/config`, `auth/oidc/role/human-readonly`, `auth/oidc/config` and
  `identity/group`.

[`verify.sh`](verify.sh) never prints the client secret, tokens or secret values — only mount,
config, role, group, policy and token metadata. Full details are in
[`examples/basic/README.md`](examples/basic/README.md).

## Rotation and revocation

- **Rotate the client secret:** create a new secret for the same client at the provider, re-write
  `auth/oidc/config` with the new value (keeping discovery URL, client ID, `bound_issuer` and
  `default_role`), confirm a login, then delete the old secret at the provider.
- **Rotate the role:** edit [`config/oidc-role-human-readonly.json`](config/oidc-role-human-readonly.json)
  and re-write it, or mint a new role name (`human-readonly-v2`), switch users to it and delete the
  old role. Changes apply to the next login; existing tokens keep their TTL.
- **Rotate group mappings:** re-write `identity/group name="vault-readonly" type="external"` with
  the new policy list, or delete the external group to remove the policy from every member at
  their next login.
- **Revoke issued tokens:** `vault token revoke -mode=path "<LOGIN_PATH>"` using the `path` shown by
  `vault token lookup` for an OIDC-issued token (the browser callback path
  `auth/oidc/oidc/callback`), per-token `vault token revoke "<ACCESSOR>"` via
  `vault token revoke -accessor`, or `vault token revoke "$TOKEN"`.
- **Revoke leases** created by those tokens: `vault lease revoke "<LEASE_ID>"` or
  `vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"`.
- **Disable the method:** `vault auth disable oidc/` — revokes every token it issued and removes
  its config, roles and mount accessor.

Exact commands are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `error checking oidc discovery URL` (or a TLS/timeout error) when writing `auth/oidc/config` | Vault cannot fetch `<OIDC_DISCOVERY_URL>/.well-known/openid-configuration`: wrong base URL, a `/.well-known/...` suffix was included, DNS/proxy issue, or an internal CA. | Use the issuer base URL only; check reachability from the Vault host; for a private CA add `oidc_discovery_ca_pem=@/path/to/ca.pem`. |
| Browser shows `redirect_uri` / `invalid_redirect_uri` error at the provider | The redirect URI does not match exactly on both sides (scheme, `localhost` vs `127.0.0.1`, port, trailing slash) or was not added to the IdP client. | Make `allowed_redirect_uris` and the IdP client registration identical: `http://localhost:8250/oidc/callback` for the CLI, `https://<VAULT_HOST>/ui/vault/auth/oidc/oidc/callback` for the UI. |
| `invalid redirect_uri` returned by Vault when opening the callback | Vault rejected `redirect_uri` because it is not in the role's `allowed_redirect_uris`. | Add the exact URI to the role and register it at the provider; use `port=<port>` and register `http://localhost:<port>/oidc/callback` for a non-default CLI port. |
| Login fails at the callback with a token exchange / `invalid_client` error | Wrong `oidc_client_secret` (rotated at the IdP but not in Vault, or stale config), or the client is public instead of confidential. | Re-write `auth/oidc/config` with the current client ID and secret; never print the read-back. |
| `failed to verify ID token signature` / issuer or audience errors | ID token signed by a different issuer than configured, key rotation not yet picked up, or `bound_issuer` does not equal the `iss` claim exactly. | Set `bound_issuer` to the issuer URL from the discovery document (often the same as `oidc_discovery_url`); wait for the provider to publish keys in the discovery JWKS; check clock sync. |
| `claim "sub" is missing` or an error naming `user_claim` | The configured `user_claim` is not present (or not a string) in your provider's ID token. | Start simple: keep the only required claim `user_claim` and set it to a stable string claim your provider emits (e.g. `sub`, `email` or `preferred_username`). |
| Login succeeds but the token is missing a policy | The IdP did not put the group in the token (missing scope/claim), `groups_claim` names the wrong claim, or no external group with the exact same name has the policy. | Request the groups scope on the role (`oidc_scopes`), set `groups_claim` to the claim your provider emits (JSON pointer syntax is supported for nested claims), and create `identity/group name="<group>" type="external" policies="..."`. |
| `role with oidc role_type is not allowed` when calling `auth/oidc/login` directly | Direct JWT login was attempted against an `oidc` role; OIDC roles only work through the browser flow. | Use `vault login -method=oidc role=human-readonly` (or `auth_url` + callback). |
| `vault login -method=oidc` prints the URL but no browser opens | Headless host, SSH session, or browser blocked. | Open the printed URL manually on any machine with access to the provider, or pass `skip_browser=true`; the callback must still reach the listener on `localhost:8250` (use SSH port forwarding if the login runs remotely). |
| UI login fails after CLI login works | The UI uses a different redirect URI (`/ui/vault/auth/oidc/oidc/callback`) that is not in the role or not registered at the provider. | Add the UI callback URI to `allowed_redirect_uris` and to the IdP client. |
| `missing client_id or client_secret` at login | `auth/oidc/config` was never written with OIDC credentials (offline stub only). | Run the Part 2 steps in [`examples/basic/README.md`](examples/basic/README.md) against a reachable provider. |

## Security notes

- **The provider is the authentication authority.** MFA, lockout and password policy live at the
  IdP; Vault trusts the signed ID token. Protect IdP group membership as carefully as you protect
  Vault policies — anyone who can add themselves to the mapped group gets the mapped policy.
- **Least privilege:** the role carries only `oidc-readonly-app` (read `secret/data/app/config`
  and the caller's own token metadata). Keep a separate role/external group per access tier instead
  of adding policies to one broad role.
- **Short TTLs:** `token_ttl=30m`, `token_max_ttl=4h` on the role and matching mount tuning
  (`-default-lease-ttl=30m -max-lease-ttl=4h`). A human who needs access again simply logs in
  again; the IdP re-checks them each time.
- **Blast radius:** a stolen OIDC token reads one KV secret for at most 4 hours and expires on its
  own; revoke it by accessor or disable the mount. `token_type=service` (not `batch`) so tokens
  can be inspected, renewed and revoked individually.
- **Issuer pinning:** always set `bound_issuer` so a token from a different provider or tenant
  cannot be replayed against Vault. Consider `bound_claims` (e.g. email domain or tenant ID) when
  the provider hosts multiple audiences.
- **Client secret hygiene:** the client secret is a high-value credential — anyone holding it plus
  the client ID can impersonate Vault at the token endpoint. Keep it in a secrets manager, pass it
  through stdin JSON or a short-lived environment variable, never commit it, and never print the
  `auth/oidc/config` read-back in full (masking differs by version).
- **Redirect URIs are exact-match allowlists.** Register only `http://localhost:8250/oidc/callback`
  and your Vault UI callback; never register wildcard or unrelated URLs at the provider.
- **Never enable `verbose_oidc_logging` in production** — it logs raw ID tokens and claims to the
  Vault server log.
- **Default policy stays on:** issued tokens also carry `default` unless you set
  `token_no_default_policy=true`, which is rarely desirable.
- Enterprise-only controls (multi-tenant isolation, policy-as-code guardrails) are out of scope
  here and live under `operations/enterprise/`.

## Related

- Use cases: [C1.4 OIDC human login with a read-only policy](../../use-cases/common/C1.4-oidc-human-login-readonly.md)
- Sibling auth methods: [JWT](../jwt/README.md) · [LDAP](../ldap/README.md) ·
  [Userpass](../userpass/README.md)
- Foundations: [vault-core](../../vault-core/README.md)
- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verification:
  [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md) ·
  Policies: [`policies/oidc-readonly-app.hcl`](policies/oidc-readonly-app.hcl) ·
  [`policies/oidc-login-helper.hcl`](policies/oidc-login-helper.hcl)
