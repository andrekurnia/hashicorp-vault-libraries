# Transform — rotation and revocation (Vault Enterprise)

This page covers rotating keys and credentials for the Vault Enterprise Transform walkthrough, revoking tokens, deleting roles/transformations/templates, and disabling the mount. Run it from `secrets/enterprise/transform/` with `VAULT_ADDR` and an operator `VAULT_TOKEN` exported. Nothing here prints encoded or decoded values; commands that would print a fresh token capture it with `-field=token` into a shell variable.

## 1. Rotate tokenization keys

Tokenization uses a versioned key ring named after the transformation. Older tokens stay decodable until `min_decryption_version` passes the version that created them.

```bash
# Inspect current versions and rotation settings (metadata only).
vault read transform/tokenization/keys/ccn-tokenization

# Create a new key version immediately.
vault write -f transform/tokenization/keys/ccn-tokenization/rotate
vault read transform/tokenization/keys/ccn-tokenization

# Keep old versions decryptable for existing tokens while scheduling automatic
# rotation every 30 days. auto_rotate_period accepts "0" (disabled) or >= 1h.
vault write transform/tokenization/keys/ccn-tokenization/config \
  min_decryption_version=1 auto_rotate_period=720h

# Raise the minimum decryption version once no live token needs older versions.
# This is a metadata change only: old tokens below this version stop decoding.
vault write transform/tokenization/keys/ccn-tokenization/config \
  min_decryption_version=2 auto_rotate_period=720h
```

## 2. Trim old tokenization key versions (irreversible)

`trim` permanently forgets versions below `min_available_version`. It cannot be raised above `latest_version` or used to go below `min_decryption_version` semantics safely — raise `min_decryption_version` first, confirm no token depends on old versions, then trim.

```bash
vault read transform/tokenization/keys/ccn-tokenization

vault write transform/tokenization/keys/ccn-tokenization/trim \
  min_available_version=2

vault read transform/tokenization/keys/ccn-tokenization
```

Any token created under a trimmed version can never be decoded again. Treat trimming as data destruction, not maintenance.

## 3. Rotate FPE keys and migrate ciphertext

FPE transformations have no standalone rotate call in the endpoints used here. Rotation means creating a new transformation with fresh internal key material (for example `tweak_source=internal` on a new name), then either re-encoding data or re-wrapping it in place with `transform/rewrap/<role>`:

```bash
# Example: add a second transformation using the same template and role.
vault write transform/transformations/fpe/ccn-fpe-v2 \
  template=builtin/creditcardnumber tweak_source=internal allowed_roles=payments

# Add it to the role so applications may use it.
vault write transform/role/payments \
  transformations=ccn-fpe,ccn-fpe-v2,ccn-masking,ccn-tokenization,acct-fpe

# Re-wrap one ciphertext value from the old transformation to the new one.
# (value is the encoded ciphertext produced by ccn-fpe.)
vault write transform/rewrap/payments \
  value="<ENCODED_VALUE>" \
  decode_transformation=ccn-fpe \
  transformation=ccn-fpe-v2
```

For imported keys (not used in the walkthrough), the API exposes import and `import_version` endpoints under `transform/transformations/fpe/<name>/import` and `transform/transformations/tokenization/<name>/import`. Old FF3-1 ciphertexts are migrated the same way as above with `rewrap` (FF3-1 to FF1). Once all data has been re-encoded or re-wrapped, remove the old transformation from the role and delete it (section 6).

## 4. Snapshot tokenization state before destructive changes

Before disabling the mount, migrating clusters, or trimming aggressively, take a tokenization snapshot so mappings can be restored:

```bash
# Snapshot endpoints operate on the tokenization transformation name.
vault read -format=json transform/transformations/tokenization/snapshot/ccn-tokenization \
  > tokenization-snapshot.json
chmod 600 tokenization-snapshot.json
```

The snapshot contains tokenization state. Store it encrypted, restrict access, and delete it (`rm -f tokenization-snapshot.json`) once it is no longer needed. Restore with the matching `/restore/ccn-tokenization` endpoint.

## 5. Revoke tokens and leases

Transform issues **no leases**, so nothing is revoked through `sys/leases`. Revoke the application token by accessor (or directly if it is still in a shell variable):

```bash
vault token revoke "$APP_TOKEN"

# Or, without the token value:
# vault list -format=json auth/token/accessors
# vault token revoke -mode=accessor "<ACCESSOR>"
```

If an application token leaked, revoking it is immediate; the Transform transformations themselves are not credentials and do not need to be replaced unless their key material is suspected compromised (then rotate as in sections 1 and 3).

## 6. Delete the role, transformations, and template

Delete in dependency order: a transformation cannot be deleted while a role lists it, and a template cannot be deleted while a transformation uses it. Built-in templates and alphabets cannot be deleted.

```bash
vault delete transform/role/payments
vault delete transform/transformation/ccn-fpe
vault delete transform/transformation/ccn-fpe-v2   # only if created in section 3
vault delete transform/transformation/ccn-masking
vault delete transform/transformation/ccn-tokenization
vault delete transform/transformation/acct-fpe
vault delete transform/template/acct-number

vault list transform/role || true
vault list transform/transformation || true
vault list transform/template || true
```

If a delete is rejected with a dependency error, read the role or transformation that still references the object and update it first.

## 7. Delete the ACL policies

Delete ACL policies after every token bound to them is revoked, so no live token points at a missing policy.

```bash
vault token revoke "$APP_TOKEN" || true
vault policy delete payments-app
vault policy delete transform-admin
```

## 8. Disable the mount and verify removal

Disabling the mount is the final, irreversible cleanup: it destroys the mount's keys, tokenization mappings, templates, and transformations, and removes the listener state for `transform/`.

```bash
vault secrets disable transform/
vault secrets list -format=json | grep -c '"transform/"' || echo "transform/ mount is gone"

# Read-only verification after teardown reports the missing objects; that is expected.
bash verify.sh || true

# Remove any local artefacts created above.
rm -f tokenization-snapshot.json
```

Confirm the three policy names are gone (`vault list sys/policies/acl`), confirm `vault read transform/role/payments` returns not-found, and confirm no `transform/` line appears in `vault secrets list`. Uninstall the local `transform` mount reference from any application configuration or agent template that pointed at `<VAULT_ADDR>/v1/transform/encode/payments`; requests to a disabled mount return 404 (or 403 for a token without the remaining policy), not a stale error.
