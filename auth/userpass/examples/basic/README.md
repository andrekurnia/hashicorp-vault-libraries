# auth/userpass — basic walkthrough (dev server, login, self-service password change)

This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`).
It is **local development only**: storage lives in RAM and disappears when the process exits.
Nothing here touches a real cluster, real users or production data.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`). `jq` is optional (used for parsing in a few spots).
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
export ROOT_TOKEN="$VAULT_TOKEN"       # keep the operator token for the admin steps below
vault status                           # Sealed: false, Storage: inmem
```

## Step 2 — write the policies

```bash
vault policy write userpass-login ../../policies/userpass-login.hcl
vault policy write userpass-admin ../../policies/userpass-admin.hcl
vault policy list
vault policy read userpass-login
```

## Step 3 — enable the auth method and set mount TTLs

```bash
vault auth enable userpass
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h userpass/

# Optional (Vault 1.13+): lock a username out after 5 failed logins for 15 minutes.
vault auth tune \
  -user-lockout-threshold=5 \
  -user-lockout-duration=15m \
  -user-lockout-counter-reset-duration=15m \
  userpass/

vault auth list -detailed
vault read sys/auth/userpass/tune      # default_lease_ttl 1h, max_lease_ttl 4h
```

## Step 4 — create a user with an explicit policy and TTLs

```bash
# Placeholder password only: pick a throwaway value for this lab and never reuse a real one.
vault write auth/userpass/users/alice \
  password="<USER_PASSWORD>" \
  token_policies="userpass-login" \
  token_ttl=1h \
  token_max_ttl=4h

vault list auth/userpass/users         # keys: [alice]
vault read auth/userpass/users/alice   # policies and TTLs only; the password is never returned
```

The same write through the HTTP API uses the sample payload in
[`../../config/user-alice.json`](../../config/user-alice.json):

```bash
curl -s --request POST \
  --header "X-Vault-Token: $VAULT_TOKEN" \
  --data @../../config/user-alice.json \
  "$VAULT_ADDR/v1/auth/userpass/users/alice" > /dev/null
```

## Step 5 — log in as alice and inspect the token she receives

`VAULT_TOKEN` takes precedence over the CLI token helper, so unset it before logging in as alice;
otherwise every later command would keep using the operator token. The operator token stays in
`ROOT_TOKEN`.

```bash
unset VAULT_TOKEN

# Vault prompts for the password (input hidden). Type the <USER_PASSWORD> from Step 4.
vault login -method=userpass username=alice

vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable|type)"'
# policies includes "default" and "userpass-login"; ttl is about 1h.
```

Check what the token may do. `vault token capabilities` answers "what can this token do here?":

```bash
vault token capabilities auth/userpass/login/alice                 # [create update]
vault token capabilities auth/userpass/users/alice/password        # [update]
vault token capabilities auth/userpass/users/bob/password          # [deny]
vault token capabilities auth/userpass/users/alice                 # [deny]
vault policy list                                                  # permission denied (expected)
```

## Step 6 — self-service password change

The `/password` endpoint needs only `update` on `auth/userpass/users/alice/password`, which the
`userpass-login` policy grants to alice for her own user only. It does **not** let her rewrite her
policies or TTLs (that requires `update` on `auth/userpass/users/alice`, which she does not have).

```bash
vault write auth/userpass/users/alice/password password="<NEW_USER_PASSWORD>"

# Prove the new password works and the old one no longer does.
vault login -method=userpass username=alice     # enter <NEW_USER_PASSWORD>
vault token lookup -format=json | grep -E '"(display_name|policies|ttl)"'

# Return to the operator token for the admin steps.
export VAULT_TOKEN="$ROOT_TOKEN"
vault token lookup -format=json | grep -E '"(display_name|policies|ttl)"'
```

The operator can also reset a password directly (rewriting the user entry) and read the
metadata back:

```bash
vault write auth/userpass/users/alice \
  password="<USER_PASSWORD>" \
  token_policies="userpass-login" \
  token_ttl=1h \
  token_max_ttl=4h
vault read auth/userpass/users/alice
```

## Step 7 — verify

Run the read-only checks and compare with the expected result in
[`../../verify.sh`](../../verify.sh):

```bash
bash ../../verify.sh
```

## Step 8 — rotate / revoke / tear down

All rotation, revocation and teardown commands (revoke alice's tokens, change or delete the user,
disable the mount, delete policies, stop the dev server) are in
[`../../rotate-revoke.md`](../../rotate-revoke.md). On the dev server, stopping the process with
`Ctrl+C` discards everything because storage is in memory.

## What just happened (why it is designed this way)

- **Deny by default:** alice's token carried exactly `default` + `userpass-login`. Every capability
  probe outside her login path and her own `/password` path answered `[deny]`.
- **Two different write paths for passwords:** `auth/userpass/users/alice` (operator, rewrites the
  whole user entry including policies) versus `auth/userpass/users/alice/password` (self-service,
  update-only, password only). Separating them is what makes least-privilege self-service possible.
- **A password change does not revoke existing tokens.** Tokens alice already holds stay valid
  until their TTL (max 4h here) or until you revoke them; see `rotate-revoke.md`.
- **Short TTLs:** `token_ttl=1h` keeps the default token short and `token_max_ttl=4h` caps renewals.
  The mount itself is also tuned to 1h/4h so any future user cannot exceed the mount ceiling.
- **Why this stays a lab method:** a shared, long-lived password is a weak authenticator for
  production workloads. Use OIDC or LDAP for humans and AppRole, Kubernetes, JWT or a cloud auth
  method for machines; see `../oidc/README.md`, `../ldap/README.md`, `../approle/README.md`.
