# Username & password auth method — static user/password login for labs and break-glass access

`auth/userpass/` shows how to enable Vault's built-in username & password auth method, create a
user with least-privilege policies and explicit TTLs, log in from the CLI, and let that user rotate
their own password without granting them admin rights.

- **Vault edition:** Vault Community Edition (OSS). Works on every edition.
- **Minimum Vault version:** Vault 1.15+ for the CLI flags shown (the method itself exists in all
  1.x releases; user-lockout tuning needs Vault 1.13+).
- **Mount path used here:** `auth/userpass/` (the default).

## What it is

The `userpass` auth method stores usernames and passwords **inside Vault's storage** (bcrypt
hashes, never plaintext) and exchanges a correct username/password pair for a Vault token. Each
user entry carries token settings: policies, `token_ttl`, `token_max_ttl` and optional CIDR or
use-count bounds. It has no connection to any external directory: user accounts live and die with
the auth mount.

| Concept | One-line meaning |
|---|---|
| User entry `auth/userpass/users/<name>` | Stored password hash + token settings (policies, TTLs, bounds) |
| Login `auth/userpass/login/<name>` | POST username + password, receive a Vault token |
| `auth/userpass/users/<name>/password` | Self-service password change (update-only path) |
| Mount tune | `default_lease_ttl` / `max_lease_ttl` ceiling applied to every token the mount issues |

## When to use it / When NOT to use it

### When to use it

- **Local labs, demos and training** where you want a human login without an identity provider.
- **Break-glass / bootstrap operators** on a small, tightly controlled cluster, with strong unique
  passwords, MFA enforced upstream and short TTLs.
- **Testing policy behaviour** for human-style logins before wiring OIDC or LDAP.

### When NOT to use it

- **Production workloads or CI/CD.** Never embed a username/password in an application or pipeline;
  a static password is long-lived, shared easily and hard to rotate everywhere. Use
  [AppRole](../approle/README.md), [Kubernetes](../kubernetes/README.md), [JWT](../jwt/README.md)
  or the cloud auth methods ([AWS](../aws/README.md), [GCP](../gcp/README.md),
  [Azure](../azure/README.md)).
- **Real workforce identity.** For humans in production use [OIDC](../oidc/README.md) (SSO with an
  identity provider) or [LDAP](../ldap/README.md) (directory credentials), so leavers are disabled
  in one place and MFA is enforced by the IdP. Migration path:
  [M1.9 — auth migration userpass to OIDC](../../use-cases/mid/M1.9-auth-migration-userpass-to-oidc.md).
- **Anywhere you would have to share one account between people.** One user entry per person.

## How it works

```
  operator (root/admin token)                     user alice
        │                                              │
        │ vault write auth/userpass/users/alice        │ vault login -method=userpass username=alice
        │   password=<pw> token_policies=userpass-login│   (password prompt is hidden)
        ▼   token_ttl=1h token_max_ttl=4h             ▼
 ┌────────────────────────────────────────────────────────────────────┐
 │ Vault · userpass/ auth mount                                       │
 │   user entry "alice": bcrypt hash + policies + token_ttl/max_ttl   │
 │   login handler: verify hash → mint token (default + userpass-login)│
 └────────────────────────────────────────────────────────────────────┘
        │                                              │
        │ token: policies=[default, userpass-login]    │ allowed by policy:
        │ ttl≈1h, max_ttl=4h, renewable                │   auth/userpass/login/alice      (create, update)
        ▼                                              ▼   auth/userpass/users/alice/password (update)
   Vault API (every request: authenticate → authorize by policy → audit)
```

Step by step:

1. The operator enables the method (`vault auth enable userpass`) and tunes the mount's
   `default_lease_ttl` and `max_lease_ttl`, which cap every token the mount can issue.
2. The operator creates a user with `password=...`, `token_policies`, `token_ttl` and
   `token_max_ttl`. Vault stores only a bcrypt hash; reading the user never returns the password.
3. The client posts username + password to `auth/userpass/login/<username>`. Vault checks the hash
   and returns a token with the user's policies (`default` plus `token_policies`) and TTL.
4. To change her own password, the user writes to `auth/userpass/users/<username>/password`. That
   path needs only `update`, so a self-service policy can grant it without granting `update` on
   the whole user entry (which would let the user change her own policies and TTLs).

## Prerequisites

- **Edition:** OSS or Enterprise; no license needed.
- **Version:** Vault 1.15+ for the CLI shown (`vault auth tune` flags, `vault login -method=userpass`).
- **Dev server enough?** Yes — the whole walkthrough runs on `vault server -dev`
  (**in-memory, local development only**). Nothing leaves localhost.
- **Tools:** `vault` CLI on `PATH`; `jq` optional; `curl` only for the HTTP API payload example.

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). In short:

```bash
export VAULT_ADDR="<VAULT_ADDR>"       # local dev: http://127.0.0.1:8200
export VAULT_TOKEN="<ROOT_TOKEN>"      # operator token; root only on a throwaway dev server

# 1. Least-privilege policies
vault policy write userpass-login policies/userpass-login.hcl   # self-service: login + own password
vault policy write userpass-admin policies/userpass-admin.hcl   # operator: manage users/*

# 2. Enable and tune the mount (explicit TTL ceiling)
vault auth enable userpass
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h userpass/

# 3. Create a user with explicit TTLs
vault write auth/userpass/users/alice \
  password="<USER_PASSWORD>" \
  token_policies="userpass-login" \
  token_ttl=1h \
  token_max_ttl=4h

# 4. Inspect metadata (list returns names, read returns policies/TTLs only)
vault list auth/userpass/users
vault read auth/userpass/users/alice

# 5. Log in as the user: unset VAULT_TOKEN first (the env var beats the CLI token helper),
#    then enter the password at the hidden prompt; the session token replaces the operator token.
unset VAULT_TOKEN
vault login -method=userpass username=alice

# 6. Self-service password change with the user's own token
vault write auth/userpass/users/alice/password password="<NEW_USER_PASSWORD>"
```

Files in this folder:

| File | Purpose |
|---|---|
| [`policies/userpass-login.hcl`](policies/userpass-login.hcl) | Login for `alice` + self-service password update on her own path |
| [`policies/userpass-admin.hcl`](policies/userpass-admin.hcl) | Operator: list users and create/read/update/delete `auth/userpass/users/*` |
| [`config/user-alice.json`](config/user-alice.json) | HTTP API payload for `POST /v1/auth/userpass/users/alice` |
| [`config/setup-userpass.sh`](config/setup-userpass.sh) | CLI payload script (reads the password from an env var) |

## Verification

After the walkthrough, confirm the mount, tune and user metadata (read-only, never prints the
password):

```bash
vault read sys/auth/userpass/tune
# default_lease_ttl 1h, max_lease_ttl 4h, token_type default-service

vault list auth/userpass/users
# Keys
# ----
# alice

vault read auth/userpass/users/alice
# token_policies  [default userpass-login] (or the list you set)
# token_ttl       ...
# token_max_ttl   ...

vault token capabilities auth/userpass/users/alice/password
# [update] when run with alice's token; [create update ...] or [deny] depending on your token
```

Run the scripted checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

Expected output shape: `[OK] policy userpass-login exists`, `[OK] policy userpass-admin exists`,
`[OK] auth/userpass/ mount present`, `[OK] user alice exists`, followed by the tune, user metadata,
current-token and capability lines and `All auth/userpass checks completed.` Any missing policy,
mount or user prints `[FAIL]` and exits non-zero.

## Rotation and revocation

- **Password rotation:** operator `vault write auth/userpass/users/alice password="<NEW_USER_PASSWORD>" ...`
  or self-service `vault write auth/userpass/users/alice/password password="<NEW_USER_PASSWORD>"`.
- **Token revocation:** `vault token revoke -accessor "<ACCESSOR>"`, or
  `vault token revoke -prefix "auth/userpass/login/alice"` for every session of one user. A
  password change alone does **not** revoke existing tokens.
- **Leaver:** `vault delete auth/userpass/users/alice`.
- **Full removal:** `vault auth disable userpass/` deletes all users and revokes everything the
  mount issued; then `vault policy delete userpass-login userpass-admin`.

Full commands, verification of removal and dev-server cleanup: [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Login fails (`invalid username or password`) | Wrong password, unknown user, or the user is locked out after repeated failures | Reset with `vault write auth/userpass/users/<user> password="<NEW_USER_PASSWORD>"`; check lockout state with `vault read sys/auth/userpass/tune` |
| `Code: 403` after logging in, calling `vault list auth/userpass/users` | The user's token only has `userpass-login`, which grants no read/list on users | Expected; run admin commands with an operator token holding `userpass-admin` |
| `vault write auth/userpass/users/alice/password ...` returns `permission denied` | Token's policy lacks `update` on `auth/userpass/users/alice/password` | Attach `userpass-login` to the user entry, or run as operator |
| User's token TTL is longer than expected | User entry has no `token_ttl`/`token_max_ttl`, so mount or global defaults apply | Set `token_ttl` and `token_max_ttl` on the user and lower the mount ceiling with `vault auth tune` |
| Login fails with `user is locked out` | User lockout is tuned and the failure threshold was reached (Vault 1.13+) | Wait `user_lockout_duration`, or clear the lockout by re-tuning, e.g. `vault auth tune -user-lockout-disable=true userpass/` |
| `username cannot be empty` / invalid username | Usernames are lowercased and limited to alphanumerics plus `_ - .`; cannot start with `-` or `.` or end with `.` | Rename the user entry accordingly |
| Password appears in `~/.bash_history` | Password was passed as a CLI argument | Use the interactive `vault login -method=userpass username=<user>` prompt (hidden input) and avoid `password=` in shell history |

## Security notes

- **Lab and break-glass only.** A static password is a shared secret; for production humans use
  [OIDC](../oidc/README.md) or [LDAP](../ldap/README.md), for workloads use
  [AppRole](../approle/README.md), [Kubernetes](../kubernetes/README.md), [JWT](../jwt/README.md)
  or a cloud auth method. GitHub auth is also PAT-based and legacy for CI —
  see [`../github/README.md`](../github/README.md).
- **Least privilege by path:** the login policy names `auth/userpass/login/alice` exactly (no
  wildcard) and grants only `update` on `auth/userpass/users/alice/password`. Never grant a user
  `auth/userpass/users/*` — that would let them create users, change their own policies and raise
  their TTLs.
- **TTLs everywhere:** mount `default_lease_ttl=1h`, `max_lease_ttl=4h`; user `token_ttl=1h`,
  `token_max_ttl=4h`. Tokens are renewable only up to `token_max_ttl`.
- **Blast radius:** a leaked userpass token is limited to its policies and expires within
  `token_max_ttl`; revoke immediately with `vault token revoke -prefix "auth/userpass/login/<user>"`.
- **Password change ≠ revocation:** rotate the password and revoke existing tokens.
- **Audit:** every login is a request in Vault's audit devices (password is HMAC'd in the audit
  log, not plaintext) — see [`operations/audit/README.md`](../../operations/audit/README.md).
- **Hardening:** enable user lockout (Vault 1.13+) with
  `vault auth tune -user-lockout-threshold=5 -user-lockout-duration=15m userpass/`, and optionally
  pin user entries to expected networks with `token_bound_cidrs` — see
  [`operations/hardening/README.md`](../../operations/hardening/README.md).

## Related

- Use cases: [C1.16 — userpass self-service password](../../use-cases/common/C1.16-userpass-self-service-password.md),
  [C1.4 — OIDC human login (read-only)](../../use-cases/common/C1.4-oidc-human-login-readonly.md),
  [C1.15 — token and policy troubleshooting](../../use-cases/common/C1.15-token-policy-troubleshooting.md),
  [M1.9 — migrate userpass to OIDC](../../use-cases/mid/M1.9-auth-migration-userpass-to-oidc.md).
- Sibling auth methods: [token](../token/README.md), [approle](../approle/README.md),
  [kubernetes](../kubernetes/README.md), [jwt](../jwt/README.md), [oidc](../oidc/README.md),
  [ldap](../ldap/README.md), [cert](../cert/README.md), [aws](../aws/README.md),
  [gcp](../gcp/README.md), [azure](../azure/README.md), [github](../github/README.md).
- Foundations: [vault-core](../../vault-core/README.md) (tokens, policies, leases).
- Identity and audit: [secrets/identity](../../secrets/identity/README.md),
  [operations/audit](../../operations/audit/README.md).
