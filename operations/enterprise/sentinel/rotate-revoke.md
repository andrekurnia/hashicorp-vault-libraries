# Sentinel — rotation and revocation (Vault Enterprise)

Sentinel policies are configuration objects, not credentials, so "rotation" here means rewriting a policy (new rule body or new enforcement level) and re-testing it, while "revocation" means removing the policies, the tokens that carry the RGPs, and the demo data. Everything below is written for a Vault Enterprise cluster where the walkthrough in [`examples/basic/README.md`](examples/basic/README.md) has been run; adjust names if you changed them. Run from `operations/enterprise/sentinel/` with `VAULT_ADDR` and an operator `VAULT_TOKEN` exported. None of these commands print secret values.

## 1. Rotate a policy body or its enforcement level

Writing an existing policy again replaces it. There is no separate "change enforcement level" call: include the new `enforcement_level` in the write. Review the change offline first with `sentinel test` (`cd config && sentinel test`) when you edit the `.sentinel` files.

```bash
# Re-apply the EGP (for example after editing config/deny-prod-delete.sentinel).
vault write sys/policies/egp/deny-prod-delete \
  policy=@config/deny-prod-delete.sentinel \
  paths="secret/data/prod/*,secret/metadata/prod/*,secret/delete/prod/*,secret/undelete/prod/*,secret/destroy/prod/*" \
  enforcement_level=hard-mandatory

# Re-apply the RGPs.
vault write sys/policies/rgp/restrict-token-ttl \
  policy=@config/restrict-token-ttl.sentinel \
  enforcement_level=hard-mandatory

vault write sys/policies/rgp/restrict-token-policies \
  policy=@config/restrict-token-policies.sentinel \
  enforcement_level=soft-mandatory

# Confirm the new settings.
vault read sys/policies/egp/deny-prod-delete
vault read sys/policies/rgp/restrict-token-ttl
vault read sys/policies/rgp/restrict-token-policies
```

Tightening order: raise enforcement levels (`advisory` -> `soft-mandatory` -> `hard-mandatory`) only after the rules pass `sentinel test` and a dry run with non-root tokens. Loosening order: lower the level or narrow `paths` first, then rewrite the rule body.

## 2. Rotate a policy name (rename)

Policy names are part of the API path and, for RGPs, part of every token's `policies` list. To rename safely:

```bash
# 1. Write the new policy alongside the old one.
vault write sys/policies/rgp/restrict-token-ttl-v2 \
  policy=@config/restrict-token-ttl.sentinel \
  enforcement_level=hard-mandatory

# 2. Re-mint tokens that carry the old RGP name so they carry the new one
#    (RGPs are attached by name at token creation; existing tokens keep the old name).
vault token create -policy=app-readonly -policy=restrict-token-ttl-v2 \
  -ttl=1h -renewable=false -field=accessor

# 3. Once no live token uses the old name, delete it (see section 5).
```

For EGPs the rename is simpler: write the new EGP with the same `paths`, then delete the old one.

## 3. Rotate the tokens that carry RGPs

RGPs are evaluated against the token's creation TTL and attributes, so a legitimate change of TTL means minting a new token and revoking the old one. List and revoke by accessor so the token value never has to be handled again:

```bash
vault list -format=json auth/token/accessors | grep -o '"[^"]*"' | head -n 5   # inspect accessors only

# Revoke one token (all of its child tokens are revoked with it).
vault token revoke -mode=accessor "<TOKEN_ACCESSOR>"

# Revoke the demo tokens directly if you still have them in shell variables.
# vault token revoke "$PROD_ADMIN_TOKEN"
# vault token revoke "$LONG_TOKEN"
# vault token revoke "$APP_TOKEN"
# vault token revoke "$MINTER_TOKEN"
```

Tokens created by the `auth/token/create` endpoint from the minter token are children of the minter; revoking the minter revokes them. Orphan child tokens must be revoked individually by accessor. Expired or revoked tokens drop out of `vault list auth/token/accessors` automatically.

## 4. Remove seed data and reset the demo KV mount

The EGP blocks deletes on production paths, so remove it (or temporarily lower its scope) before cleaning the seeded data. For a lab cluster, disabling and re-enabling the demo mount is the fastest clean slate:

```bash
vault secrets disable secret/
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
```

On a cluster where `secret/` is the real KV mount, do not disable it. Instead remove only the demo paths after the EGP is deleted: `vault kv metadata delete secret/metadata/prod/payments/config`, `.../prod/app/db`, `.../staging/payments/config`.

## 5. Delete the Sentinel policies

```bash
# Deleting an EGP removes it from every path it was attached to.
vault delete sys/policies/egp/deny-prod-delete

# RGP deletion removes the policy from all tokens/entities/groups that reference it.
vault delete sys/policies/rgp/restrict-token-ttl
vault delete sys/policies/rgp/restrict-token-policies
```

If an RGP must stop applying without being deleted, detach it instead: re-mint the affected tokens without `-policy=<rgp-name>`, or remove the name from the Identity entity/group (`vault write identity/entity/id/<ENTITY_ID>` and `identity/group/id/<GROUP_ID>` accept the remaining policy list).

## 6. Delete the demo ACL policies

Delete ACL policies only after every token that used them is revoked, so no token is left pointing at a missing policy:

```bash
vault policy delete sentinel-admin
vault policy delete prod-data-admin
vault policy delete app-readonly
vault policy delete token-minter
```

`prod-data-admin` is the deliberately broad demo policy; deleting it is the most important cleanup step of the four.

## 7. Delete local artefacts

The walkthrough does not create files on disk beyond the repository's tracked policies. If you copied `.sentinel` files or export files elsewhere for testing, remove those copies; do not leave exported tokens, accessors, or JSON command output in shared scratch directories. Check shell history for `export` lines that set the Vault token variable and clear them if a real token was ever typed.

## 8. Verify removal

```bash
vault list sys/policies/egp || true     # expected: no deny-prod-delete
vault list sys/policies/rgp || true     # expected: no restrict-token-* entries
vault list sys/policies/acl || true     # expected: no demo ACL policy names
vault read sys/policies/egp/deny-prod-delete 2>&1 || true   # expected: 404 / no policy found

# The read-only verifier reports remaining example objects; after full teardown
# it will report missing policies as [FAIL] or [WARN], which is expected.
bash verify.sh || true
```

When everything above is deleted, the cluster is back to plain ACL policy evaluation; no Sentinel policy in this folder remains enforced anywhere.
