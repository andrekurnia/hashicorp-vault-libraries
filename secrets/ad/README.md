# Active Directory (AD) secrets engine — Vault-managed passwords for AD service accounts

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ for this repository (the `ad` secrets engine is **deprecated as of Vault 1.13** and maintained in maintenance mode)

> **Deprecated as of Vault 1.13 — maintenance mode.** The Active Directory (AD) secrets engine has been deprecated as of the Vault 1.13 release. HashiCorp continues to support it in maintenance mode for six major Vault releases: bugs and security issues are fixed, but no new features are added. The official documentation now steers new deployments to the **LDAP secrets engine configured with the Active Directory schema**. The endpoints and payloads in this folder remain supported during the maintenance window and are accurate for Vault 1.15+; treat this engine as a compatibility path for existing deployments, not a greenfield choice.

## What it is

The `ad` secrets engine manages the passwords of **pre-existing** Active Directory service accounts. You configure a bind account (`binddn` / `bindpass`) and a directory URL; you then create roles that each map to one AD service account. When an application reads `ad/creds/<role>`, Vault binds to AD over LDAP/LDAPS, rotates the service account's password if the configured TTL has elapsed, and returns the account's `username`, `current_password` and `last_password`.

| Operation | Endpoint | CLI |
| --- | --- | --- |
| Configure directory connection and password TTLs | `POST /ad/config` (`GET` omits `bindpass`) | `vault write ad/config ...` |
| Create a role for one AD service account | `POST /ad/roles/:role_name` (verifies the account exists in AD) | `vault write ad/roles/<role> ...` |
| Read a role | `GET /ad/roles/:role_name` | `vault read ad/roles/<role>` |
| Read the managed password | `GET /ad/creds/:role_name` | `vault read ad/creds/<role>` |
| Rotate the bind account's password | `POST /ad/rotate-root` | `vault write -f ad/rotate-root` |
| Rotate a managed account's password now | `POST /ad/rotate-role/:role_name` | `vault write -f ad/rotate-role/<role>` |
| Optional: lend/return pools of accounts | `/ad/library/:set_name` and `/check-out`, `/check-in`, `/status` | `vault write ad/library/...` |

## When to use it / When NOT to use it

**Use it when**

- You already run the AD secrets engine and need to keep it working during the maintenance window.
- Applications need the password of an existing AD service account rotated on a schedule and fetched from Vault instead of stored in configuration.
- You want optional check-out/check-in lending of a small pool of AD service accounts via library sets.

**Do not use it when**

- You are starting a new deployment. Use the **LDAP secrets engine with the Active Directory schema** instead — that is where HashiCorp's documentation now directs AD use cases.
- You need Vault to create or delete AD accounts. The AD engine manages passwords of accounts that already exist; it does not provision them.
- Vault cannot reach a domain controller over LDAPS (or StartTLS). Configuring a role and reading credentials both talk to AD.
- You need local UNIX accounts, OpenLDAP or another directory — use the LDAP secrets engine.
- You need truly dynamic identities tied to a lease. Here the accounts are static and only their passwords rotate; for dynamic cloud credentials see the AWS, Azure and GCP engines.

## How it works

```
 app ──(Vault token, policy ad-creds-app)──► GET ad/creds/svc-billing
                                               │
                              ad/config: binddn + bindpass, url ldaps://<AD_HOST>,
                                         ttl 1h, max_ttl 24h
                              ad/roles/svc-billing: service_account_name=<AD_SERVICE_ACCOUNT_UPN>, ttl 1h
                                               ▼
                              AD domain controller (LDAP over TLS):
                                password older than ttl? -> set a new Vault-generated password
                                               │
            ◄── username + current_password (+ last_password for cut-over)

 admin ──► vault write -f ad/rotate-root                 rotates the bind account's password
 admin ──► vault write -f ad/rotate-role/svc-billing     forces a password rotation now
```

- **Config writes are not validated.** Per the API docs, `ad/config` does not confirm that the supplied bind credentials are valid or sufficiently privileged; the first role write or credential read proves that.
- **Role writes verify the account exists.** Adding a role looks up `service_account_name` in AD, so role creation needs a working `ad/config` and directory connectivity.
- **Rotation is lazy.** The password is rotated when its TTL has passed and the next `ad/creds` read (or an explicit `rotate-role`) happens; the response carries the new `current_password` and the previous `last_password`.
- **No lease per password.** `ad/creds/<role>` returns the managed password itself; there is no per-request dynamic credential. Access control is the policy on that one path.

## Prerequisites

- Vault OSS 1.15+; `vault` CLI on `PATH`; `jq` optional.
- A throwaway `vault server -dev` instance is enough for the local steps: enabling the mount, writing the policy, minting a scoped token and capability probes never contact AD.
- Configuring the engine needs a **non-production** Active Directory domain and:
  - LDAPS reachable from Vault (`ldaps://<AD_HOST>`, or StartTLS with `starttls=true`) and the AD CA certificate if the certificate is not publicly trusted,
  - a dedicated bind account whose `binddn` is a full distinguished name that identifies exactly one object (for example `CN=<AD_BIND_ACCOUNT>,OU=ServiceAccounts,DC=example,DC=com`), with rights to reset passwords of the managed service accounts,
  - pre-existing service accounts to manage (one per role),
  - a break-glass account that can reset the bind account's password and rewrite `ad/config` — the docs list "Vault can't store the rotated bindpass, so it becomes unknown" as a risk of `rotate-root`.
- Role creation and credential reads fail on an unconfigured dev server; those steps are isolated in a provider-configured reference section in the walkthrough.

## Step-by-step walkthrough

Full copy-paste steps are in [`examples/basic/README.md`](examples/basic/README.md). In summary, from the repository root:

```bash
# 1. Application policy: read one role's managed password only
vault policy write ad-creds-app secrets/ad/policies/ad-creds-app.hcl

# 2. Enable the engine with explicit mount TTL bounds
vault secrets enable -path=ad -default-lease-ttl=1h -max-lease-ttl=24h ad

# 3. Mint a narrowly scoped application token and check capabilities
vault token create -policy=ad-creds-app -ttl=15m -display-name=ad-creds-app -field=token

# 4. (Provider-configured, not on dev) directory connection and role
vault write ad/config @secrets/ad/config/ad-config.json
vault write ad/roles/svc-billing @secrets/ad/config/role-svc-billing.json
```

Files used:

- [`policies/ad-creds-app.hcl`](policies/ad-creds-app.hcl) — application policy: `read` on `ad/creds/svc-billing` only.
- [`config/ad-config.json`](config/ad-config.json) — placeholder payload for `ad/config` (`binddn`, `bindpass`, `url`, `userdn`, `certificate`, TLS flags, `ttl` 1h, `max_ttl` 24h).
- [`config/role-svc-billing.json`](config/role-svc-billing.json) — role payload (`service_account_name`, `ttl` 1h).
- [`config/library-billing.json`](config/library-billing.json) — optional library set payload (two service accounts, `ttl` 1h, `max_ttl` 4h).

## Verification

[`verify.sh`](verify.sh) is read-only and never calls `ad/creds/<role>`. It prints config metadata (the API never returns `bindpass`), role metadata and capability probes:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash secrets/ad/verify.sh
```

Expected output shape on the local walkthrough (no AD configured):

```
== Active Directory secrets engine mount ==
[OK] ad/ mount present
Path  Type  Accessor  Default TTL  Max TTL  ...
ad/   ad    ad_xxxx   1h           24h      ...
== Directory config metadata (bindpass is never returned) ==
[INFO] ad/config not configured (expected on the local walkthrough; needs a reachable AD domain)
== Capability probes for current token ==
  ad/creds/svc-billing         -> [read]
  ad/roles/svc-billing         -> deny
  ad/config                    -> deny
  ad/rotate-root               -> deny
All ad checks completed.
```

Once `ad/config` exists, the script also prints `binddn`, `url`, `userdn`, `ttl`, `max_ttl` and, when the role exists, `service_account_name`, `ttl`, `last_vault_rotation` and `password_last_set`.

## Rotation and revocation

- **Rotate a managed account's password:** the password rotates lazily when the role/config TTL elapses, or immediately with `vault write -f ad/rotate-role/svc-billing`.
- **Rotate the bind account's password:** `vault write -f ad/rotate-root`. Read the risks first: the docs note the rotated `bindpass` may become unknown to Vault, so keep a break-glass account that can reset the bind account and rewrite `ad/config`; also ensure `binddn` is a full DN identifying exactly one object.
- **Revoke access:** `vault token revoke` on the application token; revoking leases under `ad/creds/<role>` clears Vault-side leases if any were issued, but it does **not** change the AD password — use `rotate-role` for that.
- **Remove resources:** `vault delete ad/roles/svc-billing`, optional library set `vault delete ad/library/<set>`, `vault secrets disable ad/`, `vault policy delete ad-creds-app`.

All destructive commands with expected results are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `ad/config` write succeeded but role creation fails with an LDAP bind or permission error | Config writes do not validate credentials; binddn/bindpass may be wrong or under-privileged | Rewrite `ad/config` with credentials that can reset the managed accounts' passwords; confirm LDAPS reachability and the CA certificate |
| Role write fails: service account not found | Vault verifies the account exists in AD when the role is created | Check `service_account_name` spelling/UPN and that `userdn` covers the account |
| `vault read ad/creds/<role>` returns an LDAP error | Wrong URL, TLS trust failure, expired bind password, or unreachable domain controller | Check `vault read ad/config` (no `bindpass` shown), CA certificate, `starttls`/`insecure_tls`; reset bindpass and rewrite `ad/config` if needed |
| Password is unchanged between reads within the TTL | Rotation is lazy and TTL-driven by design | Use `vault write -f ad/rotate-role/<role>` to force rotation, or wait for `ttl` (1h) |
| `rotate-root` returns 200 with a warning | A root credential rotation is already in progress | Wait for it to finish; avoid concurrent rotations |
| `rotate-root` leaves the bind account unusable | Documented risk: the password is changed in AD while Vault may not be able to store it, so it becomes unknown | Use the break-glass account to reset the bind account password, then `vault write ad/config` with the new value |
| Role write rejected: TTL above maximum | Role `ttl` exceeds `ad/config` `max_ttl` | Keep role `ttl` (1h) <= `max_ttl` (24h) <= mount `max_lease_ttl` |
| Library check-out fails: no accounts available | Every account in the library set is currently checked out | Inspect `vault read ad/library/<set>/status`, check accounts back in, or add accounts to the set |
| Documentation links for AD redirect to the LDAP engine | The AD engine is deprecated as of Vault 1.13 | Keep using these endpoints during maintenance mode, and plan migration to the LDAP secrets engine with the Active Directory schema |

## Security notes

- **The bind account is a high-value credential.** `binddn`/`bindpass` can reset passwords of every managed service account. Grant it the minimum AD rights (reset password on the managed accounts only), store it only in `ad/config`, and remember `vault read ad/config` never returns `bindpass`.
- **`rotate-root` needs a break-glass plan.** The docs describe rotation of `bindpass` as becoming unknown to Vault in some cases; keep an out-of-band account that can reset the bind account, and use a full DN for `binddn` so the rotation targets exactly one object.
- **Least-privilege application policy.** `ad-creds-app` grants `read` on `ad/creds/svc-billing` only. Role, config, rotation and library administration stay with operators, so a compromised app token cannot retarget roles or rotate the bind account.
- **One role per service account, scoped in AD.** Give each managed account the narrowest AD permissions it needs; Vault handles its password, AD handles what the account may do.
- **Short TTLs and explicit rotation.** `ad/config` `ttl` 1h / `max_ttl` 24h and role `ttl` 1h bound how long a password lives before the next read rotates it. Rotate on demand after suspected exposure with `rotate-role`.
- **Library sets are shared pools.** `disable_check_in_enforcement` defaults to false; keep it that way so an account cannot be lent out twice without being returned.
- **Deprecated surface.** Run the engine in maintenance mode with the same scrutiny as any credential-issuing component, and treat migration to the LDAP secrets engine with the Active Directory schema as planned work.
- **Read-only verification.** `verify.sh` reads metadata only; it never calls `ad/creds/<role>`.

## Related

- [`../aws/README.md`](../aws/README.md) — the dynamic-credential pattern for cloud IAM, where credentials themselves are leased.
- [`../ssh/README.md`](../ssh/README.md) — another example of short-lived, policy-scoped credentials for infrastructure access.
- [`../identity/README.md`](../identity/README.md) — map directory logins and groups onto Vault entities and policies.
- [`../../integrations/vault-agent/README.md`](../../integrations/vault-agent/README.md) — how applications can fetch Vault-managed credentials instead of hard-coding them.
- [`../database/README.md`](../database/README.md) — dynamic database credentials with leases, for comparison with this static-account model.
- [`../../vault-core/README.md`](../../vault-core/README.md) — policies, tokens and leases.
