# Identity — entities, entity aliases, groups and templated policies in Vault's built-in identity store

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ (entities, entity aliases, internal/external groups, group aliases and identity-templated policies are available in every supported release)

> **This is not an enableable secrets engine.** `identity/` is a **built-in system backend** that every Vault server runs automatically. There is no `vault secrets enable identity`, no mount path to create or tune, and no mount lease TTLs. It shows up in `vault secrets list` as type `identity` and is managed only through the `identity/*` API endpoints and the policies that gate them.

## What it is

The identity store gives every human and machine a single, stable identity inside Vault and lets that identity carry policies across any number of auth methods.

| Object | Endpoint | Purpose |
| --- | --- | --- |
| **Entity** | `/identity/entity`, `/identity/entity/id/:id`, `/identity/entity/name/:name` | The canonical identity record (for example `alice`) with `metadata` and optional direct `policies` |
| **Entity alias** | `/identity/entity-alias`, `/identity/entity-alias/id/:id` | Maps a login identity from one auth method (`name` + `mount_accessor`) onto an entity |
| **Internal group** | `/identity/group` with `type = "internal"` | Explicit membership (`member_entity_ids`, `member_group_ids`) and **the only group type that holds `policies`** |
| **External group** | `/identity/group` with `type = "external"` | Group whose members are supplied by an external identity provider; cannot hold policies itself, but can be a member of an internal group |
| **Group alias** | `/identity/group-alias`, `/identity/group-alias/id/:id` | Maps a group name reported by an auth method onto a group (`canonical_id`) |
| **Templated policy** | Policy HCL using `{{identity.entity.id}}` and friends | Path patterns resolved per token from the caller's entity/group at request time |

Templating parameters supported in policy paths include `identity.entity.id`, `identity.entity.name`, `identity.entity.metadata.<key>`, `identity.entity.aliases.<mount_accessor>.id|name|metadata.<key>|custom_metadata.<key>` and `identity.groups.ids.<group id>.name|metadata.<key>` / `identity.groups.names.<group name>.id|metadata.<key>`. Only `path` values can be templated.

## When to use it / When NOT to use it

**Use it when**

- Users log in through more than one auth method (userpass, LDAP, OIDC, Kubernetes…) and should resolve to the same identity and get the same policies.
- You want group-based policy assignment: policies live on internal groups, and membership is managed explicitly or fed from an external directory via group aliases.
- You need per-entity isolation in paths without writing one policy per user — for example each user may read/write only `secret/data/users/<entity-id>/*`.
- You want audit records attributable to a durable entity rather than a rotating token display name.

**Do not use it when**

- You need a place to store secrets. Identity entities hold metadata, not secret values.
- You are trying to configure an authentication method. Identity maps what an auth method reports; it does not authenticate anyone itself.
- You want an external IdP connection. OIDC/LDAP auth methods perform the federation; identity only records the resulting aliases.
- You are looking for a dynamic credential engine. Identity issues no credentials and no leases.

## How it works

```
                        ┌─────────────────────────────────────────────────────────┐
 auth method login      │                     identity store (built-in)            │
 (userpass, ldap, oidc) │                                                         │
   alice @ userpass ───►│ entity alias (name=alice, mount_accessor=auth_userpass_x)│
                        │        │ canonical_id                                   │
                        │        ▼                                                │
                        │ entity "alice"  metadata: team=platform                 │
                        │        │ member_entity_ids                             │
                        │        ▼                                                │
                        │ internal group "platform-team"  policies:               │
                        │        [identity-self-service]                          │
                        │        ▲ member_group_ids                               │
                        │ external group "sso-engineering" ◄── group alias        │
                        │        "engineering" @ mount accessor (IdP-fed)         │
                        └─────────────────────────────────────────────────────────┘
                                                 │
 token issued at login: policies = token policies + entity policies
                                    + policies of every internal group the entity is in (incl. via nested groups)
                                                 │
 request:  GET secret/data/users/<entity-id>/prefs   ← path "secret/data/users/{{identity.entity.id}}/*"
           template resolves from the token's entity → only the caller's own path matches
```

- **Identity policies are computed when the token is created.** Attaching a policy to an entity or group affects tokens issued *after* the change; existing tokens keep the policies they were issued with until they expire or are renewed/re-issued.
- **Templated paths resolve per request.** A token whose entity is `alice` can only match `{{identity.entity.id}}` to alice's id. A token with no entity cannot resolve the parameter and is denied — the safe default.
- **External groups never hold policies.** Policies live on internal groups; external groups (populated from an IdP via group aliases) are nested into internal groups with `member_group_ids`.
- **No mount lifecycle.** Nothing to enable, tune or disable: the store exists on every server, including a `vault server -dev` instance.

## Prerequisites

- Vault OSS 1.15+; `vault` CLI on `PATH`.
- `jq` is required for one command in the walkthrough (reading the `userpass/` mount accessor from `vault auth list -format=json`); a `jq`-free `awk` alternative is shown in a comment. `grep`/`awk` cover the rest.
- A throwaway `vault server -dev` instance is enough for the **entire** walkthrough. The dev server automatically mounts a KV v2 engine at `secret/`, which the templated policy uses.
- No external directory or IdP is needed. The userpass auth method is built into Vault; the external group / group alias steps are illustrative because userpass does not emit group memberships (an LDAP or OIDC mount accessor would in a real deployment).

## Step-by-step walkthrough

Full copy-paste steps are in [`examples/basic/README.md`](examples/basic/README.md). In summary, from the repository root:

```bash
# 1. Policies: an identity operator policy and a templated self-service policy
vault policy write identity-admin secrets/identity/policies/identity-admin.hcl
vault policy write identity-self-service secrets/identity/policies/identity-self-service.hcl

# 2. An auth method to log in with (built-in userpass), with explicit token TTL bounds
vault auth enable -path=userpass userpass
vault auth tune -default-lease-ttl=15m -max-lease-ttl=1h userpass/

# 3. Entity + entity alias bound to the userpass mount accessor
vault write identity/entity name="alice" metadata=team="platform"
vault write identity/entity-alias name="alice" canonical_id="<ENTITY_ID>" mount_accessor="<AUTH_MOUNT_ACCESSOR>"

# 4. External group + group alias, then internal group carrying the policy and members
vault write identity/group name="sso-engineering" type="external"
vault write identity/group-alias name="engineering" canonical_id="<EXTERNAL_GROUP_ID>" mount_accessor="<AUTH_MOUNT_ACCESSOR>"
vault write identity/group name="platform-team" type="internal" policies="identity-self-service" \
  member_entity_ids="<ENTITY_ID>" member_group_ids="<EXTERNAL_GROUP_ID>"

# 5. Log in as alice and exercise the templated policy
vault write auth/userpass/users/alice password="<ALICE_PASSWORD>" token_ttl=15m token_max_ttl=1h
vault write -field=token auth/userpass/login/alice password="<ALICE_PASSWORD>"
```

Files used:

- [`policies/identity-admin.hcl`](policies/identity-admin.hcl) — operator policy for entities, aliases, groups, group aliases and lookups.
- [`policies/identity-self-service.hcl`](policies/identity-self-service.hcl) — templated policy: read own entity record, read/write own KV v2 space under `secret/users/{{identity.entity.id}}/`.
- [`config/entity-alice.json`](config/entity-alice.json), [`config/entity-alias-alice.json`](config/entity-alias-alice.json) — entity and entity-alias payloads.
- [`config/group-internal-platform.json`](config/group-internal-platform.json), [`config/group-external-sso.json`](config/group-external-sso.json), [`config/group-alias-engineering.json`](config/group-alias-engineering.json) — internal group, external group and group-alias payloads.

## Verification

[`verify.sh`](verify.sh) is read-only: it checks policies, the built-in store, entity and group records (metadata and membership only), and capability probes. It never reads KV values and prints no secrets:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash secrets/identity/verify.sh
```

Expected output shape:

```
== Built-in identity store ==
[OK] identity/ present in vault secrets list (built-in system backend; nothing to enable)
== Entities ==
[OK] identity/entity/name/alice exists
  "id": "...",
  "name": "alice",
  "policies": [...],
== Groups ==
[OK] identity/group/name/platform-team exists
  "type": "internal",
  "policies": [
    "identity-self-service"
  ],
== Capability probes for current token ==
  identity/entity/id/<ENTITY_ID>    -> ...
  identity/group/name/platform-team -> ...
All identity checks completed.
```

## Rotation and revocation

- **There is no "identity root credential" to rotate** and no mount to disable. Rotation in identity means reviewing and updating membership, aliases and metadata, and removing stale aliases when an auth method is replaced.
- **Membership changes take effect on new tokens.** Removing an entity from an internal group stops future tokens from inheriting its policies; existing tokens keep them until they expire. Use short `token_ttl` values and revoke tokens when you need immediate effect.
- **Auth mount replacement changes accessors.** An entity alias or group alias is bound to a mount accessor; disabling and re-enabling an auth method creates a new accessor, so aliases must be recreated or remapped.
- **Removing identity data:** delete group aliases, groups, entity aliases and entities; delete policies; disable the auth mount used for the walkthrough (`userpass/`). Entities cannot be disabled from the mount; the store has no `secrets disable`.
- **Never run `vault secrets disable identity/`.** It is a built-in system backend, not a user mount.

All destructive commands with expected results are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Templated policy denies everything for a logged-in user | Token has no entity, or the entity has no alias for the auth mount that issued it | Create the entity and entity alias (matching alias name and mount accessor) before login, then log in again |
| Token policies lack the group policy right after adding the entity to a group | Identity policies are resolved when the token is created | Re-authenticate (or let the token expire) to obtain a token that includes the group's policies |
| `vault write identity/entity-alias ...` fails: alias already exists | The alias name is already mapped to another entity under the same mount accessor | Use one alias per auth-mount identity; delete the stale alias or merge entities with `identity/entity/merge` |
| Group write fails when setting `policies` on an external group | External groups cannot carry policies by design | Put policies on an internal group and add the external group via `member_group_ids` |
| Group alias created but the group has no members | The auth method in use does not report group memberships (userpass does not) | Bind group aliases to LDAP/OIDC mount accessors that emit group claims |
| `vault read identity/entity/id/<other-id>` works for an entity that should be isolated | A policy grants a broader path (wildcard or admin policy) than the templated one | Check `vault token capabilities` for the path and audit attached policies |
| `vault secrets enable identity` is not something you can run | `identity/` is a built-in system backend, not an enableable engine | Nothing to enable or tune; manage via `identity/*` endpoints |
| Token still sees old identity after merging two entities | The token stores the entity id resolved at login | Re-authenticate after the merge |
| `vault read identity/group/...` 403 for the templated self-service user | The self-service policy grants only `identity/entity/id/<own id>` read and own KV paths | Expected; grant group read only to `identity-admin` operators |

## Security notes

- **Identity administration is privilege administration.** Anyone with `identity-admin`-style access can attach any entity (including their own) to a group carrying powerful policies. Treat the policy in `policies/identity-admin.hcl` as a privileged credential, keep it off application tokens, and audit group-membership changes.
- **Template on immutable values.** `{{identity.entity.id}}` is server-assigned and stable. Do not build access paths on metadata or names that the entity itself can modify.
- **Self-service is read-only on identity.** `identity-self-service` reads the caller's own entity record and touches only the caller's KV prefix; it grants no entity or group update capability, so a user cannot promote themselves.
- **Policies only on internal groups.** Nested external groups inherit nothing on their own; the internal group is the unit that carries policy, which keeps IdP-driven membership and Vault policy separate.
- **Alias hygiene.** One alias per auth-mount identity per entity. An alias shared between two people collapses them into one identity; a stale alias can re-attach an old identity to a recycled username. Remove aliases when users leave.
- **Short tokens make identity changes fast.** With `token_ttl` 15m and `token_max_ttl` 1h, removing a user from a group takes effect within 15 minutes; revoke tokens immediately for urgent removal.
- **Audit attribution.** With entities in place, audit records can be tied to a durable identity rather than an opaque token; enable an audit device.

## Related

- [`../totp/README.md`](../totp/README.md) — per-user TOTP factors that can be wired to entity-aware policies.
- [`../ssh/README.md`](../ssh/README.md) — SSH access that follows the same entity/group policies.
- [`../../auth/userpass/README.md`](../../auth/userpass/README.md) — the login method used in the walkthrough.
- [`../../use-cases/common/C1.4-oidc-human-login-readonly.md`](../../use-cases/common/C1.4-oidc-human-login-readonly.md) — OIDC human login; external IdP logins and their groups arrive in Vault as entity aliases and external groups.
- [`../../use-cases/mid/M1.8-policy-architecture-templated.md`](../../use-cases/mid/M1.8-policy-architecture-templated.md) — templated policy architecture use case.
- [`../../vault-core/README.md`](../../vault-core/README.md) — policies, tokens and leases.
