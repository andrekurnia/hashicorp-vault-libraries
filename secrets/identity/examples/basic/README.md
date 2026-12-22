# Identity — basic walkthrough

Give one user (`alice`) a durable entity in Vault's built-in identity store, map her userpass login onto that entity, grant her a templated self-service policy through an internal group, and prove with capability checks and real requests that she can read her own entity record and write only her own KV v2 space. Everything runs locally on a throwaway dev server.

> **In-memory, local development only.** This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`). Its storage, unseal key and root token live in RAM and vanish when you stop the process. Never point these steps at a shared or production cluster.

> **`identity/` is built in.** There is no enable step, no mount path to create and no TTLs to tune for identity. The dev server already carries the identity store and an automatic KV v2 mount at `secret/`; this walkthrough only configures a separate auth method (`userpass/`) to log in through.

## Prerequisites

- Vault CLI 1.15+ on `PATH` (`vault version`).
- `jq` (used once to read the `userpass/` mount accessor). A `jq`-free `awk` alternative is given in a comment at that step.
- A POSIX shell (Git Bash on Windows works).
- No external directory or identity provider. `userpass` is built into Vault; the external group / group alias steps are illustrative because userpass does not report group memberships.

## Step 0 — Prepare two terminals

```bash
# From the repository root
cd secrets/identity/examples/basic
unset VAULT_ADDR VAULT_TOKEN
```

## Step 1 — Start a throwaway Vault server (Terminal 1)

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
# Storage, unseal key and root token live in RAM and disappear on Ctrl+C.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Leave Terminal 1 running. It prints an `Unseal Key` and a `Root Token`.

## Step 2 — Point the CLI at the dev server and set walkthrough variables (Terminal 2)

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"   # the root token printed by the dev server

# Lab-only throwaway password for the userpass user created in Step 8.
USERPASS_PASSWORD="<ALICE_PASSWORD>"

vault status
```

`vault status` should report `Initialized true`, `Sealed false`.

## Step 3 — Write the two policies

```bash
vault policy write identity-admin ../../policies/identity-admin.hcl
vault policy write identity-self-service ../../policies/identity-self-service.hcl
vault policy list
```

- `identity-admin`: operator policy for entities, aliases, groups, group aliases and lookups. Note that whoever can edit groups can escalate privileges; this stays with operators.
- `identity-self-service`: templated policy. Each entity may read `identity/entity/id/{{identity.entity.id}}`, write its own KV v2 prefix `secret/data/users/{{identity.entity.id}}/*`, and read/list its metadata prefix.

## Step 4 — Enable a login method and read its mount accessor

```bash
vault auth enable -path=userpass userpass
vault auth tune -default-lease-ttl=15m -max-lease-ttl=1h userpass/

USERPASS_ACCESSOR="$(vault auth list -format=json | jq -r '.["userpass/"].accessor')"
# jq-free alternative:
# USERPASS_ACCESSOR="$(vault auth list -detailed | awk '$1=="userpass/" {print $3}')"

echo "USERPASS_ACCESSOR=$USERPASS_ACCESSOR"
vault auth list -detailed | awk 'NR==1 || /^userpass\//'
```

The **accessor** (`auth_userpass_...`) is the stable identifier that entity aliases and group aliases bind to. It is not the mount path: if the mount were disabled and re-enabled it would get a new accessor and every alias would need remapping.

## Step 5 — Create the entity for alice

```bash
vault write identity/entity name="alice" metadata=team="platform"
ENTITY_ID="$(vault read -field=id identity/entity/name/alice)"
echo "ENTITY_ID=$ENTITY_ID"
vault read identity/entity/name/alice
```

The entity is the canonical identity record. Its `id` is server-assigned, immutable, and is what templated policies resolve to. The equivalent JSON payload with the same fields is in `../../config/entity-alice.json`.

## Step 6 — Map alice's userpass login onto the entity with an entity alias

```bash
vault write identity/entity-alias \
  name="alice" \
  canonical_id="$ENTITY_ID" \
  mount_accessor="$USERPASS_ACCESSOR"

vault write identity/lookup/entity alias_name="alice" alias_mount_accessor="$USERPASS_ACCESSOR"
```

- The alias `name` (`alice`) is the identifier the auth method reports at login; here it is the userpass username. `mount_accessor` says which auth method's namespace that name belongs to.
- Create the alias **before** the user's first login so the first token already resolves to the entity.
- The lookup call shows the entity together with its `aliases` list. The equivalent JSON payload is `../../config/entity-alias-alice.json`.

## Step 7 — Create an external group with a group alias, and an internal group that carries the policy

```bash
# External group: membership is supplied by an external IdP; it cannot hold policies.
vault write identity/group name="sso-engineering" type="external"
EXT_GROUP_ID="$(vault read -field=id identity/group/name/sso-engineering)"

# Group alias: maps a group name an auth method reports ("engineering") onto the
# external group. userpass does not report groups, so this binding is illustrative;
# in a real deployment it binds to an LDAP or OIDC mount accessor.
vault write identity/group-alias \
  name="engineering" \
  canonical_id="$EXT_GROUP_ID" \
  mount_accessor="$USERPASS_ACCESSOR"

# Internal group: explicit members and the self-service policy. The external group
# is nested inside it, so any member the IdP later adds to sso-engineering would
# inherit identity-self-service too.
vault write identity/group name="platform-team" type="internal" \
  policies="identity-self-service" \
  member_entity_ids="$ENTITY_ID" \
  member_group_ids="$EXT_GROUP_ID" \
  metadata=owner="<TEAM_OWNER_EMAIL>"
GROUP_ID="$(vault read -field=id identity/group/name/platform-team)"
echo "GROUP_ID=$GROUP_ID"
vault read identity/group/name/platform-team
```

The equivalent JSON payloads are `../../config/group-external-sso.json`, `../../config/group-alias-engineering.json` and `../../config/group-internal-platform.json`.

## Step 8 — Create the userpass user with explicit token TTLs

```bash
vault write auth/userpass/users/alice \
  password="$USERPASS_PASSWORD" \
  token_ttl=15m \
  token_max_ttl=1h \
  token_policies="default"
```

The auth role intentionally carries only `default`. `identity-self-service` is *not* attached here: alice receives it because her entity is a member of the internal group `platform-team`, and identity policies are computed when her token is issued.

## Step 9 — Log in as alice and inspect the token

```bash
# Log in via the userpass endpoint and keep the token in a variable, so the CLI's
# ~/.vault-token file is not overwritten and the root token in VAULT_TOKEN is untouched.
ALICE_TOKEN="$(vault write -field=token auth/userpass/login/alice password="$USERPASS_PASSWORD")"

VAULT_TOKEN="$ALICE_TOKEN" vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|entity_id)"'
```

Expected: `policies` includes `identity-self-service` alongside `default`, `ttl` is 900 (15 minutes), and `entity_id` matches `$ENTITY_ID`. That last field is the proof the login resolved through the alias to the entity.

## Step 10 — Exercise the templated policy

```bash
# Allowed: read her own entity record (template -> her own entity ID).
VAULT_TOKEN="$ALICE_TOKEN" vault read "identity/entity/id/$ENTITY_ID"

# Denied: read a different entity by ID (template does not resolve to it).
VAULT_TOKEN="$ALICE_TOKEN" vault read "identity/entity/id/someone-else" 2>&1 || true

# Denied: group administration is operator-only.
VAULT_TOKEN="$ALICE_TOKEN" vault read identity/group/name/platform-team 2>&1 || true

# Allowed: write, read and inspect metadata in her own KV v2 space only.
VAULT_TOKEN="$ALICE_TOKEN" vault kv put "secret/users/$ENTITY_ID/prefs" theme="dark"
VAULT_TOKEN="$ALICE_TOKEN" vault kv get "secret/users/$ENTITY_ID/prefs"
VAULT_TOKEN="$ALICE_TOKEN" vault kv metadata get "secret/users/$ENTITY_ID/prefs"

# Denied: anyone else's KV prefix (template does not resolve to it).
VAULT_TOKEN="$ALICE_TOKEN" vault kv put "secret/users/someone-else/prefs" theme="dark" 2>&1 || true
```

Expected results:

- Own entity read: succeeds and shows `name` `alice`, `metadata` `team=platform`, `policies` and `aliases`.
- Other entity read: `permission denied`.
- Group read: `permission denied`.
- Own KV put/get/metadata get: succeed under `secret/data/users/<ENTITY_ID>/prefs` and `secret/metadata/users/<ENTITY_ID>/prefs`.
- Other KV put: `permission denied`, because `{{identity.entity.id}}` can only ever expand to alice's own ID.

Capability probes make the same point without attempting the requests:

```bash
VAULT_TOKEN="$ALICE_TOKEN" vault token capabilities "identity/entity/id/$ENTITY_ID"
VAULT_TOKEN="$ALICE_TOKEN" vault token capabilities "identity/entity/id/someone-else"
VAULT_TOKEN="$ALICE_TOKEN" vault token capabilities "secret/data/users/$ENTITY_ID/prefs"
VAULT_TOKEN="$ALICE_TOKEN" vault token capabilities "secret/data/users/someone-else/prefs"
VAULT_TOKEN="$ALICE_TOKEN" vault token capabilities identity/group/name/platform-team
```

Expected: `[read]`, `deny`, `[create delete read update]`, `deny`, `deny`.

## Step 11 — Verify

Run the read-only verification script. It checks the policies, the built-in identity store, entity and group records (metadata and membership only), and capability probes. It never reads KV values and never prints secrets:

```bash
bash ../../verify.sh
```

Every check should print `[OK]` (or `[INFO]` for objects you have not created yet), and the script ends with `All identity checks completed.` Full expectations are in the Verification section of [`../../README.md`](../../README.md).

## Step 12 — Rotate, revoke and tear down

Identity membership changes, token revocation, alias and entity cleanup are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a quick cleanup after this walkthrough:

```bash
vault token revoke "$ALICE_TOKEN"
vault delete auth/userpass/users/alice
vault delete identity/group/name/platform-team
vault delete identity/group/name/sso-engineering
vault delete identity/entity/name/alice          # removes the entity and its entity aliases
vault auth disable userpass/                     # removes the auth mount and its accessor
vault policy delete identity-admin identity-self-service
```

Then press `Ctrl+C` in Terminal 1 to discard the in-memory dev server.

## What just happened (why it is designed this way)

- **One identity, many logins.** The entity is the durable record; the entity alias is the mapping from one auth method's login name to that record. Add an LDAP or OIDC alias later and the same `alice` entity (and her policies) applies without rewriting policies.
- **Policies live on the internal group, not the auth role.** The userpass entry carries only `default`. `identity-self-service` reaches alice because her entity is a member of `platform-team`; removing her from the group removes the policy from her next token.
- **Templates make one policy serve everyone safely.** `{{identity.entity.id}}` resolves from the token's entity at request time. Alice's token can only name alice's paths; a token with no entity resolves nothing and is denied. That is how a single policy file avoids per-user policy sprawl.
- **Immutable identifiers only.** The template uses the server-assigned entity ID, not the name or `metadata`, so a user cannot change their way into someone else's path.
- **Self-service is read-only on identity.** Alice can read her own record and read/write her own KV prefix; she cannot update entities or groups, so she cannot add herself to a more privileged group.
- **External groups stay policy-free.** `sso-engineering` exists to receive IdP-reported members through a group alias; the policies it implies come from being nested in the internal group `platform-team`.
- **15-minute tokens bound the lag of identity changes.** Group or alias edits affect tokens issued afterwards; short `token_ttl` keeps that window small and `vault token revoke` closes it immediately.
- **Nothing to disable for identity itself.** The store is built in; teardown removes the data you created (aliases, groups, entity, policies) and the `userpass/` auth mount.
