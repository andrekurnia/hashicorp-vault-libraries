# auth/ldap — LDAP authentication (Vault OSS)

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ · **Auth method:** `ldap` (built into Vault; no external plugin) · **This folder:** `README.md`, `policies/` (`ldap-readonly-app.hcl`, `ldap-admin.hcl`), `config/` (auth config + group/user mapping payloads), `examples/basic/`, `verify.sh`, `rotate-revoke.md`.

## What it is

Vault's `ldap` auth method authenticates a human against an existing LDAP directory (OpenLDAP, 389 Directory Server, Microsoft Active Directory via LDAP, and similar) and issues a Vault token whose policies are derived from group membership and/or explicit Vault-side mappings.

The directory remains the source of truth for **who the user is** and **which groups they belong to**. Vault only holds a bind account (a read-only service account) to search the directory, plus optional explicit maps from group names or usernames to Vault policies. Nobody's directory password is ever stored in Vault, and no policy lives in the directory.

- Users authenticate with their directory username and password through `vault login -method=ldap username=<user>` (CLI), the UI, or `POST auth/ldap/login/<username>` (API).
- On success Vault creates (or reuses) an Identity entity for the user, linked by an alias named after the configured `userattr`, attaches policies from matching groups/users, and issues a token with explicit TTLs.
- Vault does **not** cache the user's password or verify future requests against the directory; the session is a Vault token with its own TTL, renewable/revocable like any other token. Disabling a user or removing them from a directory group takes effect on the **next login** (or earlier if you revoke their tokens).

This folder's example: a directory group `vault-readonly` mapped to the read-only policy `ldap-readonly-app` (read one KV v2 path and inspect its own token), plus `ldap-admin` for whoever manages the LDAP group/user mappings in Vault.

## When to use it / When NOT to use it

**Use `ldap` when**

- Your organisation already has an LDAP directory or Active Directory and humans should keep using those credentials for Vault.
- You want login to follow directory group membership (join the group -> get the policy at next login) or a small explicit map of Vault groups/users.
- You want to bootstrap human access to Vault without a separate identity provider.

**Do NOT use `ldap` when**

- Your directory has MFA / conditional access you rely on: the `ldap` method performs a plain bind with username + password, so it **bypasses AD MFA** and smart-card-only logins. Use [`../oidc/README.md`](../oidc/README.md) if your IdP fronts the directory with MFA.
- Machine workloads need credentials: use an AppRole/Kubernetes-style method rather than a human directory account.
- The only directory is a throwaway test server with no TLS: fine for local exploration, never for production.
- You need the directory itself to hold Vault policy names: the `ldap` method only derives group names; the group-name -> policy mapping is configured in Vault.
- Passwords-only single-factor access is unacceptable for the data Vault protects: pair with short TTLs (this folder uses `30m` / `4h`) or move to OIDC.

## How it works

```
 User                Vault (auth/ldap)                        LDAP directory
  |                       |                                         |
  | vault login -method=ldap username=<user> (password)             |
  |---------------------->|                                         |
  |                       | 1. bind as binddn / bindpass (service)   |
  |                       |---------------------------------------->|
  |                       | 2. search user: userdn + userattr=<user>|
  |                       |---------------------------------------->|
  |                       |<-- user DN found                        |
  |                       | 3. bind as user DN with user's password  |
  |                       |---------------------------------------->|
  |                       |<-- bind OK / invalid credentials        |
  |                       | 4. group search: groupdn + groupfilter  |
  |                       |    (or user filter) -> group names      |
  |                       |---------------------------------------->|
  |                       |<-- group names (e.g. vault-readonly)    |
  |                       |                                         |
  |                       | 5. policies = ldap/groups/<name>.policies
  |                       |    + ldap/users/<user>.policies
  |                       |    + identity external groups (optional)|
  |                       | 6. issue token (token_ttl 30m,          |
  |                       |    token_max_ttl 4h, token_type service)|
  |<-- Vault token -------|                                         |
  |                       |                                         |
  | vault kv get secret/team/app/config   (needs ldap-readonly-app) |
  |---------------------->| reads KV v2 secret                      |
```

Key points:

1. **Bind account.** Vault authenticates to the directory as `binddn`/`bindpass` to search. It only needs read/search on the user and group bases configured in `userdn`/`groupdn`.
2. **User lookup.** With `userdn` + `userattr` (default `cn`; OpenLDAP commonly `uid`, AD commonly `sAMAccountName`), Vault finds the user's DN. With `discoverdn = true` it searches without a configured `userdn`.
3. **User bind.** Vault binds as that DN with the supplied password. This is the only credential check: it is a simple LDAP bind, so AD MFA is not involved.
4. **Group resolution.** `groupdn` + `groupfilter` (default `(|(memberUid={{.Username}})(member={{.UserDN}})(uniqueMember={{.UserDN}}))`) returns group entries; `groupattr` (default `cn`) is the attribute that becomes the group name. For AD, `groupattr = "memberOf"` reads groups straight from the user entry and `use_token_groups = true` resolves nested groups. Set `anonymous_group_search = true` to search groups anonymously when the directory permits it.
5. **Policy mapping — two mechanisms, combined:**
   - **Automatic (directory group name -> Vault group):** each group name found in the directory is looked up as `auth/ldap/groups/<group-name>`. If it exists, its `policies` string is added to the token. Missing Vault group objects mean "no policy" — the login still succeeds.
   - **Explicit (user or group object in Vault):** `auth/ldap/groups/<name>` with `policies=<p1,p2>` maps a directory group name to policies; `auth/ldap/users/<username>` with `policies=<p1,p2>` and/or `groups=<g1,g2>` maps a specific username to policies or to other LDAP group objects. `groups=` on a user also adds that user to an identity external group's members.
   - **Identity external groups (optional):** if you also create `identity/group name="vault-readonly" type="external" policies="ldap-readonly-app"`, the matching LDAP group is linked as a group alias and policies apply through Identity too. The simplest setup is step 5's `auth/ldap/groups/vault-readonly`; this repository's example uses that and keeps an external group optional.
6. **Token.** Issued with `token_ttl` (role default `30m` here), capped by `token_max_ttl` (`4h` here) and the mount's `max_lease_ttl`; `token_type = service`, so it can be looked up and (within its max TTL) renewed. `token_no_default_policy = false` keeps the `default` policy on the token.
7. **Alias.** The token's entity alias is named after `userattr` (e.g. `alice`); `username_as_alias = true` changes the alias to the login username instead. `alias_metadata` (blocklist pattern) controls which user attributes are copied as metadata.

## Prerequisites

- Vault OSS 1.15 or later, unsealed and initialised, and an operator token for the setup commands.
- `vault` CLI on `PATH` (for `examples/basic/` and `verify.sh`); `curl` + `jq` only if you use the API directly.
- An LDAP directory you control (for the login section): its URL (`ldaps://...` or `ldap://...`), user base DN, group base DN, and a read-only bind account (`binddn`/`bindpass`).
- For TLS (recommended, mandatory in production): `url` starting with `ldaps://` or `ldap://` + `starttls=true`, plus the directory's CA certificate PEM in `certificate` unless your Vault host trusts it. `insecure_tls = true` is a local-testing-only escape hatch and must **never** be set in production.
- Permissions in Vault: `sudo` on `auth/ldap/*` or a policy like `policies/ldap-admin.hcl` for mapping management; normal users need no Vault policy at all to log in.

## Step-by-step walkthrough

Full copy-paste commands, with an offline Part 1 and a clearly separated "needs an LDAP directory" Part 2, are in [`examples/basic/README.md`](examples/basic/README.md). Summary:

1. **Enable and tune the mount** (dev server: `vault auth enable ldap`, then `vault auth tune -default-lease-ttl=30m -max-lease-ttl=4h ldap/`).
2. **Create the KV secret and the policies**:
   `vault kv put secret/team/app/config endpoint="https://<APP_ENDPOINT>" mode="readonly"`,
   `vault policy write ldap-readonly-app policies/ldap-readonly-app.hcl`,
   `vault policy write ldap-admin policies/ldap-admin.hcl`.
3. **Map directory group `vault-readonly` to the read-only policy** — works offline, no directory needed:
   ```bash
   vault write auth/ldap/groups/vault-readonly policies="ldap-readonly-app"
   # or: vault write auth/ldap/groups/vault-readonly - < config/ldap-group-vault-readonly.json
   ```
4. **Map one user explicitly** (optional; purely offline):
   ```bash
   vault write auth/ldap/users/alice groups="vault-readonly"
   # or: vault write auth/ldap/users/alice - < config/ldap-user-alice.json
   ```
5. **Write `auth/ldap/config`** — **needs a reachable LDAP directory**: Vault tests the connection and bind during the write, so it fails with placeholder values. Use the JSON payload from [`config/ldap-auth-config.json`](config/ldap-auth-config.json) or a stdin heredoc that expands `$LDAP_BIND_PASSWORD`:
   ```bash
   export LDAP_BIND_PASSWORD="<LDAP_BIND_PASSWORD>"   # from your secrets manager, never committed
   vault write auth/ldap/config - <<EOF
   {
     "url": "<LDAP_URL>",
     "userdn": "<LDAP_USER_DN>",
     "userattr": "uid",
     "binddn": "<LDAP_BIND_DN>",
     "bindpass": "$LDAP_BIND_PASSWORD",
     "groupdn": "<LDAP_GROUP_DN>",
     "groupattr": "cn",
     "groupfilter": "(|(memberUid={{.Username}})(member={{.UserDN}})(uniqueMember={{.UserDN}}))",
     "insecure_tls": false,
     "starttls": false,
     "connection_timeout": "30s",
     "request_timeout": "90s",
     "dereference_aliases": "never",
     "token_ttl": "30m",
     "token_max_ttl": "4h",
     "token_type": "service"
   }
   EOF
   unset LDAP_BIND_PASSWORD
   ```
6. **Log in as a directory user** (needs the directory and a real user account):
   ```bash
   vault login -method=ldap username=<user>     # password prompt is hidden; or VAULT_LDAP_PASSWORD
   vault token lookup | grep -E 'policies|ttl'
   vault kv get secret/team/app/config
   ```

### Config field reference (`vault write auth/ldap/config`)

| Field | Meaning | Example / placeholder |
| --- | --- | --- |
| `url` | Directory URL, `ldap://` or `ldaps://`. Prefer `ldaps://`; use `starttls=true` with `ldap://`. | `<LDAP_URL>` (`ldaps://ldap.example.internal`) |
| `userdn` | Base DN under which users are searched. | `<LDAP_USER_DN>` (`ou=people,dc=example,dc=internal`) |
| `userattr` | Attribute matched against the login username. Default `cn`; OpenLDAP `uid`; AD `sAMAccountName`. | `uid` |
| `binddn` | DN of the read-only search account. | `<LDAP_BIND_DN>` (`cn=vault-bind,ou=svc,dc=example,dc=internal`) |
| `bindpass` | Password of the bind account. Never literal in files: pass via env var or `changeme` placeholder. API reads return it empty. | `<LDAP_BIND_PASSWORD>` |
| `discoverdn` | If `true`, search for the user DN instead of using a fixed pattern. | `false` |
| `userfilter` | Optional LDAP filter applied to the user search (e.g. restrict to a group or `(objectClass=person)`). | `(objectClass=inetOrgPerson)` |
| `upndomain` | AD only: userPrincipalName domain; when set, logins may use `user@domain` form. | `<UPN_DOMAIN>` (`example.internal`) |
| `groupdn` | Base DN under which groups are searched. Required for group search. | `<LDAP_GROUP_DN>` (`ou=groups,dc=example,dc=internal`) |
| `groupattr` | Attribute on the group entry that carries the group name. Default `cn`; AD: `memberOf` on the user. | `cn` |
| `groupfilter` | Filter finding groups for the user; `{{.Username}}` and `{{.UserDN}}` are substituted. Default `(\|(memberUid={{.Username}})(member={{.UserDN}})(uniqueMember={{.UserDN}}))`. | see walkthrough |
| `use_token_groups` | AD: use the `tokenGroups` attribute to resolve nested group membership. | `true` (default) |
| `anonymous_group_search` | Search groups anonymously instead of with the bind account (only when the directory allows it). | `false` |
| `max_page_size` | Maximum entries per group-search page (0 = server default). | `0` |
| `insecure_tls` | Skip TLS verification. **Never `true` in production.** Local test only. | `false` |
| `starttls` | Issue StartTLS on an `ldap://` connection. | `false` |
| `certificate` | PEM CA certificate used to verify the directory's TLS certificate. | — |
| `client_tls_cert` / `client_tls_key` | Client certificate and key for mutual TLS to the directory. | — |
| `tls_min_version` / `tls_max_version` | Allowed TLS protocol range. | `tls12` |
| `connection_timeout` | TCP connect timeout. | `30s` |
| `request_timeout` | LDAP request timeout (must exceed `connection_timeout`). | `90s` |
| `dereference_aliases` | Follow LDAP aliases: `never`, `finding`, `searching`, `always`. (The API field is `dereference_aliases`; some guides abbreviate it `deref_aliases`.) | `never` |
| `username_as_alias` | Use the login username as the Identity alias name instead of `userattr`. | `false` |
| `alias_metadata` | Comma-separated blocklist pattern of user attributes not to copy into alias metadata. | `userPassword` |
| `token_ttl` | Default token TTL for logins on this mount. Default `1h`. | `30m` |
| `token_max_ttl` | Maximum token lifetime (renewal limit). Default `32h`. | `4h` |
| `token_type` | `service` (default) or `batch`. | `service` |
| `token_policies` | Policies added to every token (deprecated alias: `policies`). | `ldap-readonly-app` |
| `token_no_default_policy` | Drop the `default` policy from issued tokens. | `false` |
| `token_period` / `token_num_uses` / `token_bound_cidrs` / `token_explicit_max_ttl` | Optional token controls. | — |

### Active Directory caveats

- `userattr = "sAMAccountName"` matches ordinary AD logins; with `upndomain = "<UPN_DOMAIN>"` Vault resolves `user@domain` names via userPrincipalName. Many AD setups need `discoverdn = true` or a `userdn` plus `userfilter` because AD account DNs vary.
- Group membership: either `groupattr = "memberOf"` (groups read from the user entry; no `groupdn` needed, non-nested unless `use_token_groups = true`) or a nested-aware group query:
  `groupfilter = "(&(objectClass=group)(member:1.2.840.113556.1.4.1941:={{.UserDN}}))"` with `groupdn` pointing at a container and `groupattr = "cn"`.
- AD LDAP binds do not enforce MFA/conditional access. If AD MFA matters, use OIDC against Entra ID / ADFS instead.
- StartTLS on AD uses `ldap://` + `starttls=true`; plain `ldap://` without TLS sends the service bind password and user passwords in clear text.

## Verification

Run [`verify.sh`](verify.sh) from `auth/ldap/` with `VAULT_ADDR` exported (and a token that may read the mount):

```bash
bash verify.sh
```

It is strictly read-only. It prints `[OK]`/`[FAIL]` for: Vault status; the `ldap/` mount with its `default_lease_ttl`/`max_lease_ttl`; the `ldap-readonly-app` and `ldap-admin` policies; `auth/ldap/config` (only when written — with no directory it prints `[INFO]` and skips) showing only safe fields `url`/`userdn`/`groupdn`/`groupattr`/`groupfilter`/timeouts and **never `bindpass` or `binddn`**; the `vault-readonly` group mapping's `policies`; the `alice` user mapping's `policies`/`groups`; the `secret/team/app/config` metadata (no values); current token metadata; and capability probes for the current token. You can also confirm with the API: `vault read auth/ldap/groups/vault-readonly` and, after a real login, `vault token lookup`.

## Rotation and revocation

Full commands are in [`rotate-revoke.md`](rotate-revoke.md). In short:

- **Bind password**: rotate it in the directory first, then re-write `auth/ldap/config` with the new `bindpass` (the write re-tests the bind). `vault write -f auth/ldap/config/rotate-root` exists only where the bind account may change its own password; the standard path here is re-writing the config.
- **CA / client TLS material**: update `certificate` (or `client_tls_cert`/`client_tls_key`) by re-writing the config.
- **Tokens**: `vault token revoke -mode=path "auth/ldap/login"` (Vault 1.15+; older CLIs: `vault token revoke -prefix "auth/ldap/login/"`), `vault token revoke -accessor "<ACCESSOR>"`, or `vault token revoke "$TOKEN"`. Tokens are leases: `vault lease revoke` revokes the secret leases they hold.
- **Mappings**: `vault delete auth/ldap/groups/vault-readonly`, `vault delete auth/ldap/users/alice`, then `vault policy delete ldap-readonly-app ldap-admin`.
- **Mount**: `vault auth disable ldap/` revokes every token the mount issued and removes the config, groups and users.
- **Verification**: re-run `bash verify.sh || true` after teardown — the missing mount is reported `[FAIL]`, as expected.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault write auth/ldap/config` fails with a connection error or timeout | `url` unreachable from the Vault server host, or wrong scheme/port | Check `url` (`ldaps://host:636` / `ldap://host:389`), `connection_timeout`, and network/firewall from the Vault host. |
| Config write fails with `invalid credentials` | Wrong `binddn`/`bindpass`, or bind account locked/disabled | Re-check the bind DN and password from a directory tool (`ldapsearch -D ... -W`), re-write config with the corrected secret. |
| Config write fails with `x509: certificate signed by unknown authority` | Directory uses a private CA | Put the CA PEM in `certificate` (re-write config). Do not set `insecure_tls = true` outside local testing. |
| `vault login -method=ldap` says `invalid username or password` but the password is right | `userattr`/`userdn` mismatch (e.g. `uid` vs `sAMAccountName`), or `userfilter` excludes the user | Set `userattr` to the attribute holding the login name; check with `ldapsearch`; on AD use `sAMAccountName`/`upndomain`. |
| Login succeeds but token lacks `ldap-readonly-app` | Directory returned no matching group, or the Vault group name differs in case | Compare the group name the directory returns with `vault read auth/ldap/groups/<name>`; `groupdn`/`groupfilter`/`groupattr` must yield the exact name (`vault-readonly`). Test the filter with `ldapsearch`. |
| Token has `default` only and `groups` attribute is ignored | `groupfilter` does not match (OpenLDAP `memberUid` vs AD `member`), or `groupdn` wrong | Adjust `groupfilter`/`groupdn`/`groupattr`; AD: `memberOf` + `groupattr="memberOf"` or nested filter. |
| Directory has nested AD groups and only direct members get the policy | Group search is not nested-aware | `use_token_groups = true` with `groupattr = "memberOf"`, or the `1.2.840.113556.1.4.1941` `groupfilter` shown above. |
| `bindpass` read-back looks empty | `GET auth/ldap/config` always returns `bindpass: ""` as a security measure | Expected; the value is stored. Rotate by re-writing the full config. |
| Login works over `ldap://` in dev but not with TLS | Missing `certificate`, wrong port, or server requires StartTLS | `ldaps://host:636`, or `ldap://host:389` with `starttls=true`; add CA PEM. |
| `vault login -method=ldap`: `ldap operations error` or `successful bind must be completed` | The directory requires the bind before searching and accepts only anonymous search for the filter | `anonymous_group_search = false` (use the bind account) or give the bind account search rights on `userdn`/`groupdn`. |
| `userdn`/`groupdn` search returns `size limit exceeded` | Large directory result truncated | Narrow `userfilter`/`groupfilter` or set `max_page_size` within the server's paged-results limit. |
| Users lose access after removal from a directory group but still can call Vault | Vault token is a session independent of the directory | Revoke by accessor/path (`rotate-revoke.md`) and keep `token_ttl` short (`30m`). |

## Security notes

- **Password-based single factor.** The `ldap` method is a simple bind: it does not perform MFA, so treat it as one factor. Prefer OIDC (which can front AD/LDAP via your IdP with MFA) where available; otherwise keep TTLs short.
- **TLS is mandatory in production.** Use `ldaps://` or `starttls=true` and `certificate` pinned to your CA. `insecure_tls = true` disables verification and exposes both the bind password and user passwords on the wire — it is only for a local test directory.
- **Least-privilege bind account.** The `binddn` account only needs search/read on the user and group bases (`userdn`, `groupdn`). Do not use an administrator. Store its password only via env var/secrets manager or placeholder (`changeme` in throwaway demos); never in committed files. Vault returns `bindpass` empty on read.
- **Least-privilege policies.** `ldap-readonly-app` grants read on one KV v2 data path plus `auth/token/lookup-self`, nothing else. `ldap-admin` can manage `auth/ldap/groups/*` and `auth/ldap/users/*` only — it cannot read or change `auth/ldap/config` (which holds the bind credentials) and cannot delete policies; treat mapping-admin as a privileged role because mapping a group to a powerful policy is equivalent to granting it.
- **Short, bounded tokens.** `token_ttl = 30m`, `token_max_ttl = 4h` at the mount and explicitly again in the config payload; the mount's `max_lease_ttl` is tuned to `4h` so no role or config write can exceed it.
- **Group hygiene in the directory.** Because any directory group named `vault-readonly` maps to the policy, control who can create groups and add members in the directory (this is your Vault authorization boundary). Removing a user from the group stops future logins only; revoke their existing tokens too.
- **Entity aliases.** Keep `userattr` unique per user (`uid` or `sAMAccountName`, not a display name) so distinct users never share an Identity entity. `username_as_alias = true` is an option when the login name is not a directory attribute.
- **Offboarding.** Disable the directory account, remove directory groups, and revoke tokens by accessor or `vault token revoke -mode=path "auth/ldap/login"`.
- **Audit.** Enable the file audit device in production (not part of this folder) and alert on `auth/ldap/config` writes and `auth/ldap/login` failures.

## Related

- [`../oidc/README.md`](../oidc/README.md) — OIDC human login (recommended when your directory is fronted by an IdP with MFA).
- [`../userpass/README.md`](../userpass/README.md) — local username/password auth for small labs with no directory.
- [`../cert/README.md`](../cert/README.md) — TLS client-certificate auth for machines and operators.
- [`../../vault-core/README.md`](../../vault-core/README.md) — core Vault concepts: tokens, leases, policies, identity groups.
- [`../../use-cases/README.md`](../../use-cases/README.md) — use-case index (including human login patterns).
- [`examples/basic/README.md`](examples/basic/README.md) — copy-paste walkthrough (offline Part 1, directory-backed Part 2).
- [`verify.sh`](verify.sh) — read-only verification script.
- [`rotate-revoke.md`](rotate-revoke.md) — rotating the bind password, revoking tokens, tearing down.
- [`policies/ldap-readonly-app.hcl`](policies/ldap-readonly-app.hcl) — read-only human policy.
- [`policies/ldap-admin.hcl`](policies/ldap-admin.hcl) — minimal policy for managing LDAP group/user mappings.
- [`config/ldap-auth-config.json`](config/ldap-auth-config.json) — `auth/ldap/config` payload template.
- [`config/ldap-group-vault-readonly.json`](config/ldap-group-vault-readonly.json) — group `vault-readonly` -> `ldap-readonly-app`.
- [`config/ldap-user-alice.json`](config/ldap-user-alice.json) — explicit user `alice` -> group `vault-readonly`.
