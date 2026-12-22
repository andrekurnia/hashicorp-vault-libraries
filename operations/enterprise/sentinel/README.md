# Sentinel — Vault Enterprise policy-as-code guardrails (EGP and RGP)

**Vault Enterprise** — requires a valid Vault Enterprise license (or HCP Vault Dedicated). Sentinel policy enforcement is built into the Vault Enterprise binary; the license verification step in the walkthrough checks for the `Sentinel` feature in `sys/license/status`.

- **Edition:** Vault Enterprise (any license tier that reports the Sentinel feature). No separate module or feature flag is required for Sentinel, unlike Transform and KMIP which need the ADP module.
- **Core API/CLI verified:** `vault write sys/policies/egp/<name>`, `vault write sys/policies/rgp/<name>`, `vault read sys/policies/egp/<name>`, `vault delete sys/policies/egp/<name>`, `vault list sys/policies/egp`, `vault list sys/policies/rgp`, and the `X-Vault-Policy-Override: true` header documented in Vault's Sentinel concepts and `sys/policies` API docs.
- **What this folder contains:** three Sentinel policies in `config/` (one EGP, two RGPs) with offline unit tests, an installer script, four heavily commented ACL policies in `policies/` (operator, deliberately broad demo, least-privilege app, token minter), a runnable walkthrough in `examples/basic/README.md`, a read-only [verify.sh](verify.sh), and [rotate-revoke.md](rotate-revoke.md).

## What it is

Every Vault request is checked in two layers:

1. **ACL policies** — the classic path + capabilities allow-list. They answer "which paths may this token touch?".
2. **Sentinel policies** — policy-as-code rules written in HashiCorp Configuration Language (Sentinel) that inspect the full request and token context. They answer "under which conditions is this specific request allowed?".

Sentinel in Vault Enterprise has two policy types:

| Type | Full name | Bound to | Typical use |
| --- | --- | --- | --- |
| **EGP** | Endpoint Governing Policy | One or more **paths** (with globs such as `secret/data/prod/*` or `*`) | Path-level guardrails that apply to every caller: "no deletes on production KV", "logins must come from an allow-listed CIDR". |
| **RGP** | Role Governing Policy | **Tokens**, Identity entities, and Identity groups — attached by name the same way ACL policies are | Caller-level guardrails: token TTL ceilings, which policies a token may request for child tokens, required MFA, allowed token metadata. |

An RGP is assigned by passing its name to `vault token create -policy=<rgp-name>` (or on the entity/group), exactly like an ACL policy; you can even mix ACL and RGP names in the same `-policy` list. ACL policies and Sentinel policies live in separate namespaces of names, so an RGP cannot share a name with an ACL policy.

What Sentinel is **not**: it does not replace ACLs. A Sentinel policy returning `true` (or an undefined `main`) never grants access — the request still needs an ACL policy that allows it. Sentinel can only further restrict.

## When to use it / When NOT to use it

Use Sentinel when:

- You need **conditional** rules that ACLs cannot express: "allow KV updates but never delete", "token TTL must be ≤ 8h", "child tokens may only carry these policies", "logins only from known networks".
- You need **central, path-scoped guardrails** (EGPs) that apply even to tokens whose ACL policies are broad, for example an operator or CI policy with `delete` on `secret/data/prod/*`.
- You need **caller-scoped guardrails** (RGPs) for delegated token creation, so an automation token cannot mint a more powerful child than itself.
- You want guardrails reviewed and unit-tested like code (`sentinel test`) before they reach production.

Do NOT use Sentinel when:

- You only need plain path/capability access control — write an ACL policy in `policies/` instead; Sentinel adds evaluation overhead on every matching request.
- You are not on Vault Enterprise (or HCP Vault Dedicated) — the open-source edition silently ignores Sentinel; the example checks the license first.
- You expect `capabilities()` style checks — Vault's documented Sentinel properties do not include a capabilities helper. Design rules from `request.*`, `token.*`, `identity.*`, and `request.data` instead (as the policies here do).
- You need to protect the **root token** — root tokens bypass ACL and Sentinel checks entirely. Protecting root is a process control, not a policy control.

## How it works

Evaluation order for a request (simplified from Vault's Sentinel concepts documentation):

```text
                    +-----------------------------+
   request -------> | 1. Unauthenticated path?    |
                    |    (login, etc.)            |
                    +--------------+--------------+
                                   |
                 yes --------------+-------------- no
                  |                                |
                  v                                v
     +--------------------------+     +--------------------------+
     | skip ACL/RGP, go to EGP  |     | 2. ACL policies on token |
     |                          |     |    allow the request?    |
     |                          |     +------------+-------------+
     |                          |                  | no --> 403 permission denied
     |                          |                  | yes
     |                          |                  v
     |                          |     +--------------------------+
     |                          |     | 3. RGPs on the token,    |
     |                          |     |    entity, and groups    |
     |                          |     +------------+-------------+
     |                          |                  | fail --> 403
     |                          |                  | pass
     +------------+-------------+                  |
                  |                                |
                  +---------------+----------------+
                                  v
                 +------------------------------------------+
                 | 4. EGPs attached to the requested path  |
                 |    AND to prefix-matching paths up the   |
                 |    request path hierarchy                |
                 +---------------------+--------------------+
                                       |
             all pass --> request allowed; any fail --> 403 permission denied
```

Enforcement levels (chosen when the policy is written):

| Level | Meaning |
| --- | --- |
| `advisory` | Policy may fail; the failure is logged and shown as a warning, the request proceeds. |
| `soft-mandatory` | Policy must pass, **unless** a caller uses the override (`-policy-override` CLI flag or `X-Vault-Policy-Override: true` HTTP header). Overrides are recorded in the audit log and emit server warnings. |
| `hard-mandatory` | Policy must pass. Overrides are ignored and the request is denied. |

Once a policy is stored, its enforcement level cannot be changed in place as a separate operation — write the policy again with the new level (see [rotate-revoke.md](rotate-revoke.md)).

Key Sentinel facts for Vault:

- **`main` is the decision.** A boolean `main` (`true` allows, `false` denies). `main = rule when <cond> { ... }` makes the policy a no-op when `<cond>` is false (undefined `main`); use that for default-deny scoping.
- **Imports used here:** `strings` (`strings.has_prefix`, `strings.split`). Other documented standard imports include `time`, `sockaddr`, and Vault's `mfa` import.
- **Documented properties used in this folder:** `request.path` (leading `/` trimmed), `request.operation` (`"read"`, `"update"`, `"delete"`, …), `request.data` (raw request data), `request.unauthenticated`, `token.creation_ttl_seconds`, `token.explicit_max_ttl_seconds`, `token.period_seconds`, `token.policies`. Other documented globals include `namespace.id`/`namespace.path`, `request.connection.remote_addr`, `request.policy_override`, `request.wrapping.*`, `token.creation_time*`, `token.display_name`, `token.entity_id`, `token.metadata`, `token.num_uses`, `token.path`, `token.role`, `token.type`, `identity.entity.*`, `identity.groups.by_id`, `identity.groups.by_name`, `replication.*`, and `mfa.methods`.
- **Scope of a policy:** Sentinel policies (and EGPs/RGPs) are created inside the namespace where you write them and are not visible from other namespaces.
- **Root tokens** are not subject to Sentinel checks, and **root token generation** paths do not support EGPs.
- **Overhead:** Sentinel evaluation is slower than pure ACL evaluation; keep rules small and attach EGPs to the narrowest useful paths.

Policies in this folder:

| File | Type | Purpose |
| --- | --- | --- |
| `config/deny-prod-delete.sentinel` | EGP (`hard-mandatory`) | Deny `delete` on `secret/data/prod/*` / `secret/metadata/prod/*` and `update` on `secret/delete/prod/*`, `secret/undelete/prod/*`, `secret/destroy/prod/*`. |
| `config/restrict-token-ttl.sentinel` | RGP (`hard-mandatory`) | Tokens carrying it must have creation TTL and explicit max TTL ≤ 28800s (8h) and must not be periodic. |
| `config/restrict-token-policies.sentinel` | RGP (`soft-mandatory`) | A token carrying it may only request `app-readonly` for child tokens created via `auth/token/create*`. |

## Prerequisites

- A **Vault Enterprise** cluster (or HCP Vault Dedicated) with a valid license. The walkthrough checks `vault version` for `+ent` and `sys/license/status` for the `Sentinel` feature.
- Vault CLI on `PATH` pointed at the cluster: `export VAULT_ADDR="<VAULT_ADDR>"`, `export VAULT_CACERT="<CA_CERT_PATH>"` if using a private CA, `export VAULT_TOKEN="<ROOT_TOKEN>"` (root is used only to write policies and enable the demo KV mount).
- KV v2 enabled at `secret/` (the Vault dev server default, or `vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv`).
- Optional: the standalone **Sentinel CLI** (`sentinel`) on your workstation for `sentinel test` offline unit testing. `sentinel test` only reads `config/sentinel.hcl`, `config/*.sentinel`, and `config/test/**/*.json`; it needs no Vault cluster and no license.
- Optional: `curl` for the override-header demonstration, and `jq` if you want to script token extraction (the walkthrough uses `-field=token` instead).

## Step-by-step walkthrough

The full runnable sequence with every command, expected output, and teardown is in [`examples/basic/README.md`](examples/basic/README.md). In summary:

1. Confirm the cluster is Vault Enterprise with the Sentinel feature, then write the four ACL policies from `policies/`.
2. Enable KV v2 at `secret/` with explicit TTLs and seed `secret/data/prod/payments/config`, `secret/data/prod/app/db`, and `secret/data/staging/payments/config` with placeholder values.
3. Install the three Sentinel policies with `vault write sys/policies/egp/...` and `vault write sys/policies/rgp/...` (or run `bash config/install-policies.sh`).
4. Optional offline tests: `cd config && sentinel test` runs the JSON mocks under `config/test/` against all three policies.
5. Mint a short-lived token with the deliberately broad ACL `prod-data-admin` and show that deleting `secret/data/prod/...` is denied by the EGP even though the ACL allows it, while deleting the staging path is allowed.
6. Show the override header being ignored for the `hard-mandatory` EGP.
7. Mint a token with `-policy=app-readonly -policy=restrict-token-ttl -ttl=24h` and show its requests fail; repeat with `-ttl=1h` and show reads succeed.
8. Mint a minter token with `-policy=token-minter -policy=restrict-token-policies -policy=app-readonly`, show it can create a child with `-policy=app-readonly`, cannot create one with `-policy=prod-data-admin`, and that the `soft-mandatory` policy allows an explicit override with the header.
9. Run `bash ../../verify.sh` from `examples/basic/` for read-only verification.

## Verification

From `operations/enterprise/sentinel/examples/basic`, run [`../../verify.sh`](verify.sh) (or `bash verify.sh` from the topic folder). It never prints secret values and never modifies anything:

- prints `vault status` fields (initialized, sealed, version) and checks the binary reports `+ent`;
- reads `sys/license/status` and checks the Sentinel feature is present;
- lists `sys/policies/egp` and `sys/policies/rgp` and checks `deny-prod-delete`, `restrict-token-ttl`, `restrict-token-policies` exist, then reads their `enforcement_level` and paths metadata;
- checks the four ACL policies exist via `sys/policies/acl/<name>`;
- checks the `secret/` mount is KV v2 with the expected TTLs via `sys/mounts/secret/tune`;
- uses `vault token capabilities` to confirm the current token can manage policies (and, if `TOKEN_ACCESSOR`-style checks are not available, skips caller-specific probes cleanly with `[SKIP]`).

Manual checks that complement the script (all in the walkthrough): `vault read sys/policies/egp/deny-prod-delete`, `vault list sys/policies/rgp`, and the denied-request demonstrations.

## Rotation and revocation

Sentinel policies are configuration, not credentials, but they can go stale and must be removable. The complete procedure is in [rotate-revoke.md](rotate-revoke.md). Highlights:

- Update a policy by writing it again: `vault write sys/policies/egp/deny-prod-delete policy=@config/deny-prod-delete.sentinel paths="..." enforcement_level=hard-mandatory`. This is also how you change the enforcement level.
- Delete policies with `vault delete sys/policies/egp/<name>` (documented to remove the policy from every path it was attached to) and `vault delete sys/policies/rgp/<name>`.
- Revoke tokens that carry RGPs with `vault token revoke -accessor <ACCESSOR>`; RGPs bound to Identity entities/groups persist until removed from the entity/group.
- Rotate (not just delete) the demo: re-enable a clean KV mount with `vault secrets disable secret/` and re-seed placeholder data, or simply delete the seeded paths once the EGP is removed.
- Verify removal with `vault list sys/policies/egp`, `vault list sys/policies/rgp`, and a final `bash verify.sh` (it reports missing example objects as `[WARN]`/`[FAIL]` after teardown).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `403 permission denied` on a delete you expected to succeed | EGP `deny-prod-delete` is attached to that path and `hard-mandatory` ignores overrides | Confirm with `vault read sys/policies/egp/deny-prod-delete`; delete the EGP first if the operation is legitimate, or scope the EGP to narrower paths. |
| Every request from a token fails, including reads that its ACL allows | The token carries an RGP whose `main` evaluates to `false` for it (for example `restrict-token-ttl` on a 24h token) | Look up the token (`vault token lookup <token>`), check `policies` and `creation_ttl`; re-mint with `-ttl` within the ceiling. |
| `vault write sys/policies/egp/...` returns `400 invalid request` about fields | `policy`, `enforcement_level`, or `paths` missing, or `enforcement_level` is not one of `advisory`, `soft-mandatory`, `hard-mandatory` | Pass all three; check the spelling of `enforcement_level`. |
| RGP has no effect on requests | RGP was written but never attached to the token/entity/group, or the name collides with an ACL policy name | Attach with `vault token create -policy=<rgp-name> ...` or via `identity/entity`/`identity/group`; rename so ACL and Sentinel names do not collide. |
| Override header `X-Vault-Policy-Override: true` does not help | The failing policy is `hard-mandatory`, or the caller is not allowed to override, or the header was sent on a different request | Only `soft-mandatory` and `advisory` can be overridden. Expect a 403 for `hard-mandatory`. |
| `sentinel test` fails with undefined globals | A mock in `config/test/<policy>/` is missing a property the rule reads (`request.path`, `token.creation_ttl_seconds`, …) | Add the property to the mock's `globals` or guard the rule with `rule when` / `else` defaults as the three policies do. |
| Sentinel seems to have no effect at all | Not a Vault Enterprise cluster, or the token used is the root token (root bypasses Sentinel) | Check `vault version` for `+ent` and `sys/license/status`; test with a non-root token. |
| Login path fails after adding an EGP to `auth/*` | EGPs on unauthenticated login paths are evaluated without ACL policies; a failing `main` denies the login | Scope the EGP with `request.operation` / `request.path`, or attach it to a narrower path than `auth/*`. |
| Deleting a KV v2 version still fails although the EGP is gone | KV v2 delete/undelete/destroy are `update` operations on `secret/delete/...`, `secret/undelete/...`, `secret/destroy/...`; a cached policy or a second EGP may still match | Re-check `vault read sys/policies/egp/<name>` for every EGP listing those paths; re-run the request. |

## Security notes

- **Sentinel only restricts.** Never rely on a Sentinel policy to grant access; write the narrowest ACL you can and use Sentinel for conditions on top.
- **Root bypasses Sentinel.** Do not treat policies as protecting root; seal root generation behind operational controls and revoke root tokens promptly.
- **Prefer `hard-mandatory`** for safety guardrails (deletes, TTL ceilings). Use `soft-mandatory` only where break-glass overrides are operationally required; every override is audited, so make sure an audit device is enabled before relying on it.
- **Do not use `*` paths for EGPs** unless you truly need every path; attach EGPs to the narrowest globs and keep the in-policy path checks (as `deny-prod-delete.sentinel` does) as defense in depth.
- **Version-control the `.sentinel` files and run `sentinel test` in CI** before writing them to a cluster. A syntax error or a missing `else` can make `main` undefined; an undefined `main` means "no decision", not "deny".
- **RGP names cannot collide with ACL names**; keep a naming convention and review `vault list sys/policies/rgp` alongside `vault list sys/policies/acl`.
- **Sentinel policies are namespace-scoped.** In a multi-tenant cluster, define them inside each namespace (or a parent namespace where inheritance is intended) and review per namespace.
- **Audit everything:** enable an audit device (`operations/audit`) so denied requests, override headers, and policy writes are recorded.
- **Keep policies simple.** Evaluation runs on the request path; expensive loops over large `request.data` fields (for example huge batch writes) add latency to every matching request.

## Related

- [Example walkthrough](examples/basic/README.md)
- [Verification script](verify.sh)
- [Rotation and revocation](rotate-revoke.md)
- [Namespaces](../namespaces/README.md) — Sentinel policies are scoped to the namespace where they are created.
- [Seal wrap](../seal-wrap/README.md) — complementary Enterprise data protection.
- [DR replication](../dr-replication/README.md) and [Performance replication](../performance-replication/README.md) — `replication.*` Sentinel properties reflect these modes.
- [Vault core basics](../../../vault-core/README.md) — ACL policy and token fundamentals.
- [Token auth methods](../../../auth/token/README.md) — assigning RGPs at token creation and token roles.
- [KV secrets engine](../../../secrets/kv/README.md) — KV v2 delete/undelete/destroy paths governed by the EGP.
- [Audit devices](../../../operations/audit/README.md) — recording denials and policy overrides.
- [Transform secrets engine](../../../secrets/enterprise/transform/README.md) and [KMIP secrets engine](../../../secrets/enterprise/kmip/README.md) — other Enterprise-only engines.
- [Use cases](../../../use-cases/README.md) — where policy guardrails fit in larger designs.
