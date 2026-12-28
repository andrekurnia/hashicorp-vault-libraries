# LDAP auth method — basic walkthrough (offline mapping setup + directory-backed login)

Ordered, copy-paste walkthrough for the `auth/ldap/` folder. Run every block from the `auth/ldap/`
folder of this repository (`cd auth/ldap`) with the `vault` CLI on `PATH`.

- **Part 1** runs against a throwaway **in-memory dev server** (`vault server -dev`; in-memory, local development only) and needs **no LDAP directory**: mount enable, TTL tuning, policy,
  group/user mappings and read-backs all work offline.
- **Part 2** (writing `auth/ldap/config` and logging in) **needs an LDAP directory you control**
  and **cannot be completed on a throwaway dev server** with placeholder values: Vault connects
  and binds to the directory while validating the config write.

## Part 1 — runs on a dev server without an LDAP directory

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

### 2. Enable and tune the LDAP auth mount

```bash
# Mount-wide default TTL 30m, hard ceiling 4h for every token this mount issues.
vault auth enable ldap
vault auth tune -default-lease-ttl=30m -max-lease-ttl=4h ldap/

vault auth list -detailed | awk 'NR<=2 || /^ldap\//'
```

Expected: `ldap/` listed with type `ldap`, `default_lease_ttl` `30m0s` (1800s) and
`max_lease_ttl` `4h0m0s` (14400s).

### 3. KV v2 mount, one placeholder secret and the policies

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/team/app/config endpoint="https://<APP_ENDPOINT>" mode="readonly"

# ldap-readonly-app  - read-only human policy attached via the vault-readonly group mapping
# ldap-admin         - can manage auth/ldap/groups/* and auth/ldap/users/* only
vault policy write ldap-readonly-app policies/ldap-readonly-app.hcl
vault policy write ldap-admin policies/ldap-admin.hcl

vault policy list
```

### 4. Map the directory group `vault-readonly` to the read-only policy

This is an offline Vault object: when a later login's group search returns a group named
`vault-readonly`, Vault adds `ldap-readonly-app` to the token.

```bash
vault write auth/ldap/groups/vault-readonly policies="ldap-readonly-app"
# Equivalent, from the config payload:
# vault write auth/ldap/groups/vault-readonly - < config/ldap-group-vault-readonly.json

vault read -format=json auth/ldap/groups/vault-readonly | grep -E '"policies"'
vault list auth/ldap/groups
```

Expected: `"policies": ["ldap-readonly-app"]`, and `groups/` listing contains `vault-readonly`.

### 5. Map one user explicitly (optional, offline)

```bash
vault write auth/ldap/users/alice groups="vault-readonly"
# Equivalent, from the config payload:
# vault write auth/ldap/users/alice - < config/ldap-user-alice.json

vault read -format=json auth/ldap/users/alice | grep -E '"(policies|groups)"'
vault list auth/ldap/users
```

Expected: `"groups": ["vault-readonly"]` (and `"policies": null` or `[]`).

### 6. Verify the offline state

```bash
bash verify.sh
```

Expected: every applicable check prints `[OK]`; the config check prints
`[INFO] auth/ldap/config not written yet ...` because no directory exists yet. See
[`../../verify.sh`](../../verify.sh) for each read-only check.

## Part 2 — needs an LDAP directory you control (cannot be completed on a throwaway dev server)

Everything below requires a reachable LDAP directory **you control** with a read-only bind
account, a test user (this example uses `alice`), and a group `vault-readonly` containing that
user. Placeholder values cannot pass Vault's config validation: `vault write auth/ldap/config`
performs a live connect, bind and lookup, so it fails against `<LDAP_URL>`. Use a test directory
or a Vault instance you own, never production from a dev workstation.

### 7. Write `auth/ldap/config`

The bind password is read from an environment variable filled from your secrets manager and
expanded inside an unquoted heredoc, so it never appears in process arguments or in a file:

```bash
# Retrieved from your secrets manager at run time; never committed, never echoed.
export LDAP_BIND_PASSWORD="<LDAP_BIND_PASSWORD>"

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

The same payload with placeholder bind credentials is in
[`config/ldap-auth-config.json`](../../config/ldap-auth-config.json) — replace `<...>` markers
before use; do not commit real values. `insecure_tls` must stay `false` in production: use
`ldaps://` (or `ldap://` with `starttls=true`) and put the directory CA PEM in `certificate`.

Read back only safe fields (the API returns `bindpass` empty by design; `binddn` is omitted here
too so no account DN is printed):

```bash
vault read -format=json auth/ldap/config \
  | grep -E '"(url|userdn|userattr|groupdn|groupattr|groupfilter|starttls|insecure_tls|connection_timeout|request_timeout|dereference_aliases|token_ttl|token_max_ttl|token_type)"'
```

Expected: your URL bases, `"insecure_tls": false`, `"token_ttl": 1800`, `"token_max_ttl": 14400`.

### 8. Log in as a directory user

```bash
# Prompts for alice's directory password with hidden input (never on the command line).
vault login -method=ldap username=alice

# Automation alternative: read the password from the VAULT_LDAP_PASSWORD env var instead of the prompt.
# export VAULT_LDAP_PASSWORD="<LDAP_USER_PASSWORD>"   # from a secrets manager; unset afterwards
# vault login -method=ldap username=alice
# unset VAULT_LDAP_PASSWORD
```

Expected: `Success! You are now authenticated.` with `token_policies` containing
`ldap-readonly-app` (group mapping) and `default`, `token_ttl` around `30m` and `token_max_ttl`
`4h`. API equivalent: `POST auth/ldap/login/alice` with `{"password": "..."}` returns
`auth.client_token`; use it as `X-Vault-Token`.

### 9. Use the issued token and confirm the boundary

```bash
# Metadata only: policies, TTL and the login path that minted the token.
vault token lookup | grep -E 'policies|ttl|display_name|path'

# Read the one secret the mapped policy allows.
vault kv get secret/team/app/config

# Confirm the boundary: no write access.
vault kv put secret/team/app/config mode="other" || echo "write denied as expected"
```

Expected: `policies` contains `ldap-readonly-app` and `default`; `path` is `auth/ldap/login/alice`;
the read succeeds; the write prints `permission denied` followed by `write denied as expected`.

### 10. Re-run verification with the config in place

```bash
bash verify.sh
```

Expected: the config section now prints `[OK] auth/ldap/config is set` plus the safe fields.

## Verify

```bash
bash verify.sh
```

See [`../../verify.sh`](../../verify.sh) for each read-only check (mount, policies, safe config
fields, group/user mappings, KV metadata, token metadata, capability probes). It never prints
`bindpass` or any secret value.

## Rotate / revoke / tear down

Bind-password rotation, token revocation by path/accessor, mapping deletion and
`vault auth disable ldap/` are in [`../../rotate-revoke.md`](../../rotate-revoke.md). Short
version for the dev-server state:

```bash
# Revoke tokens minted through this mount's login path.
vault token revoke -mode=path "auth/ldap/login"

# Remove mappings, policies and the mount (disabling revokes every token it issued).
vault delete auth/ldap/users/alice
vault delete auth/ldap/groups/vault-readonly
vault policy delete ldap-readonly-app
vault policy delete ldap-admin
vault auth disable ldap/
```

## What just happened

- Part 1 built the complete authorization layer with no directory: the `ldap` mount is tuned so
  every token defaults to `30m` and can never live longer than `4h`; the Vault group
  `vault-readonly` maps the directory group of the same name to the read-only policy
  `ldap-readonly-app`; and the explicit user `alice` is linked to that group. Nothing in Part 1
  touches a directory or needs a password.
- In Part 2 Vault used the read-only bind account to find `alice`'s DN under `<LDAP_USER_DN>`,
  bound as that DN with her directory password, ran the `groupfilter` under `<LDAP_GROUP_DN>`
  and got the group name `vault-readonly`. Matching the Vault group object added
  `ldap-readonly-app` to a `service` token valid for `30m`, renewable up to `4h`.
- The directory stays the source of truth for identity and group membership; Vault stores only
  the bind account, the mappings and the issued token. Removing `alice` from the directory group
  drops the policy at her next login; already-issued tokens keep working until they expire or are
  revoked.
- Blast radius: a leaked token reads one KV secret (`secret/data/team/app/config`) and its own
  token metadata for at most 4 hours. Offboarding = disable in the directory, remove from the
  group, plus `vault token revoke -mode=path "auth/ldap/login"` or revoke by accessor.
- Note the method is password-only single factor: the LDAP bind does not enforce directory MFA.
  Keep TTLs short and use [`../../../oidc/README.md`](../../../oidc/README.md) when your IdP provides MFA.
