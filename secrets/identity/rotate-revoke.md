# Identity — rotation, revocation and cleanup

**Every command below is destructive by design.** Run them deliberately against the intended Vault target and confirm `VAULT_ADDR` and `VAULT_TOKEN` first. Removing an entity from a group or deleting an alias changes who can do what in Vault — treat these as access changes, not housekeeping.

```bash
# Check where you are pointing before running anything destructive.
echo "$VAULT_ADDR"
vault status
```

> **There is no mount to disable and no root credential to rotate.** `identity/` is Vault's built-in system backend. Never run `vault secrets disable identity/`; it is not a user mount. "Rotation" here means updating membership, metadata and aliases, and cleaning up what you created.

## 1. Rotate credentials and identity mappings

### Rotate the credential behind the login (userpass password)

```bash
# Requires the userpass user to exist; choose a new throwaway value for the lab.
vault write auth/userpass/users/alice \
  password="<NEW_ALICE_PASSWORD>" \
  token_ttl=15m \
  token_max_ttl=1h \
  token_policies="default"
```

### Rotate access by changing group membership

```bash
# Remove alice's entity from the internal group (effective for tokens issued afterwards).
ENTITY_ID="$(vault read -field=id identity/entity/name/alice)"
vault write identity/group name="platform-team" type="internal" \
  policies="identity-self-service" \
  member_group_ids="$EXT_GROUP_ID"

# Re-add her when access should return.
vault write identity/group name="platform-team" type="internal" \
  policies="identity-self-service" \
  member_entity_ids="$ENTITY_ID" \
  member_group_ids="$EXT_GROUP_ID"
```

### Rotate templated-policy content

Edit `policies/identity-self-service.hcl` or `policies/identity-admin.hcl`, then re-write the policy:

```bash
vault policy write identity-self-service policies/identity-self-service.hcl
vault policy write identity-admin policies/identity-admin.hcl
```

Policy changes apply to subsequent requests immediately, but identity-derived policy *lists* on an existing token are fixed at token creation. Re-issue tokens (log in again) if the set of attached policies changed.

### Rotate an auth mount (replaces its accessor)

If an auth method is disabled and re-enabled, the new mount gets a **new accessor**. Every entity alias and group alias bound to the old accessor stops being used at login and must be recreated against the new accessor:

```bash
vault auth list -detailed | awk 'NR==1 || /^userpass\//'   # note the new accessor
# then recreate aliases with mount_accessor="<NEW_AUTH_MOUNT_ACCESSOR>".
```

### Merge duplicate entities

When one person has accumulated two entities (for example before an alias was attached), merge them. The token's entity ID is resolved at login, so tokens issued before the merge keep the old view:

```bash
vault write identity/entity/merge \
  from_entity_ids="<DUPLICATE_ENTITY_ID>" \
  to_entity_id="$ENTITY_ID"
```

## 2. Revoke leases

The identity store issues no leases. Tokens issued by auth methods are leases; see section 3.

```bash
# No identity leases exist; listed for completeness.
vault list sys/leases/lookup/identity 2>/dev/null || true

# Generic forms if you need them for other engines on the same instance.
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix "<MOUNT_PREFIX>"
```

## 3. Revoke tokens

```bash
# Revoke alice's login token by value or by accessor.
vault token revoke "$ALICE_TOKEN"
vault token revoke -accessor "<TOKEN_ACCESSOR>"
```

Revoking the token ends the session immediately; removing an entity from a group only affects *future* tokens. For urgent access removal, do both: change membership and revoke tokens.

## 4. Remove identity data, policies and the auth mount

Order matters: delete the objects that reference others before deleting the objects they point to.

```bash
# 1. Group alias for the external group (by ID, if recorded).
vault list identity/group-alias/id 2>/dev/null || true
vault delete identity/group-alias/id/"<GROUP_ALIAS_ID>"

# 2. Groups (internal group first, then the external group).
vault delete identity/group/name/platform-team
vault delete identity/group/name/sso-engineering

# 3. Entity aliases (optional before entity deletion: deleting an entity removes its aliases).
vault list identity/entity-alias/id 2>/dev/null || true
vault delete identity/entity-alias/id/"<ENTITY_ALIAS_ID>"
vault delete identity/entity/name/alice

# 4. Policies created for the example.
vault policy delete identity-admin identity-self-service

# 5. The auth mount used only for the walkthrough (removes its userpass users and accessor).
vault delete auth/userpass/users/alice
vault auth disable userpass/
```

## 5. Verify removal

```bash
# Entity and groups should be gone.
vault list identity/entity/name 2>/dev/null || true          # expect no alice
vault list identity/group/name 2>/dev/null || true           # expect no platform-team / sso-engineering

# Policies should no longer be listed.
vault policy list | grep -c '^identity-admin$' || true          # expect 0
vault policy list | grep -c '^identity-self-service$' || true   # expect 0

# The auth mount and its accessor should be gone.
vault auth list | grep -c '^userpass/' || true                  # expect 0

# Alice's token should be invalid.
vault token lookup "$ALICE_TOKEN" 2>&1 || true                  # expect "Code: 403 ... invalid token"

# The identity store is built in and still present — that is expected.
vault secrets list | grep '^identity/' || true
```

Expected results: no leftover entity, groups, aliases or policies from the walkthrough, `userpass/` absent from `vault auth list`, and a 403 / "invalid token" error for alice's token. The `identity/` line in `vault secrets list` remains by design — it is the built-in store, not a mount you created.
