# Transit — rotate, revoke and tear down

Transit ciphertext embeds the key version it was encrypted with, so the lifecycle is:
**rotate** (new key version) -> **rewrap** stored ciphertext -> **raise the version floor**
(`min_decryption_version`) -> **revoke tokens** -> optionally **delete the key** or **disable the
mount**. Run the destructive steps deliberately, with a key-administrator token
(`transit-key-admin` policy or root on a throwaway dev server).

All commands assume the walkthrough in [`examples/basic/README.md`](examples/basic/README.md)
was run from `secrets/transit` with `VAULT_ADDR` and `VAULT_TOKEN` exported.

## 1. Rotate the key (planned rotation)

```bash
# Add a new key version (latest_version 1 -> 2). Old versions remain for decryption.
vault write -f transit/keys/orders/rotate

# Planned rotation: let Vault rotate on a schedule (minimum 1 hour; 0 disables).
# 720h = 30 days.
vault write transit/keys/orders/config auto_rotate_period="720h"

# Confirm.
vault read transit/keys/orders | grep -E '^(latest_version|min_decryption_version|min_encryption_version|auto_rotate_period)\b'
```

Rotation alone changes nothing for stored data: old ciphertext still decrypts with its own
version. Finish the rotation by rewrapping stored ciphertext and then moving the version floor.

## 2. Rewrap stored ciphertext onto the new version

`rewrap` takes ciphertext and returns ciphertext encrypted under the latest version, without
ever returning plaintext. Do this for every stored value you still need.

```bash
# Example: one value. Save the result back to your storage in place of the old ciphertext.
OLD="vault:v1:<BASE64_CIPHERTEXT>"
NEW="$(vault write -field=ciphertext transit/rewrap/orders ciphertext="$OLD")"
echo "$NEW"     # vault:v2:<BASE64_CIPHERTEXT>

# Verify it decrypts (plaintext is base64; decode it for display only).
vault write -field=plaintext transit/decrypt/orders ciphertext="$NEW" | base64 -d; echo
```

For bulk jobs, use `batch_input` on the same endpoint: each item carries `ciphertext` (plus
`context` for derived keys) and an optional `reference`, and the response returns
`batch_results` in the same order. Check your Vault version's batch limits before sending very
large batches. Read `vault read transit/keys/orders` first so you know which version is latest.

Derived keys need the same `context` on rewrap as on encrypt:

```bash
CTX="$(printf '%s' 'tenant-a' | base64)"
vault write -field=ciphertext transit/rewrap/payments ciphertext="vault:v1:<CT>" context="$CTX"
```

## 3. Retire old versions (and respond to a suspected key compromise)

Once every stored ciphertext has been rewrapped (or is expired and no longer needed), raise the
floor. This is **irreversible**: ciphertext encrypted with a version below
`min_decryption_version` can never be decrypted again.

```bash
# Decrypt/verify only with version >= 2; encrypt/HMAC/sign only with version >= 2.
vault write transit/keys/orders/config min_decryption_version=2 min_encryption_version=2

# Confirm: a v1 ciphertext is now refused, a v2 ciphertext still works.
vault write -field=plaintext transit/decrypt/orders ciphertext="vault:v1:<OLD_CT>" || echo "v1 rejected as expected"
vault write -field=plaintext transit/decrypt/orders ciphertext="$NEW" | base64 -d; echo
```

**Suspected key compromise runbook:**

1. Rotate immediately (`vault write -f transit/keys/orders/rotate`) -> new version N.
2. Rewrap all ciphertext you control onto the new version.
3. Set `min_decryption_version=N` so copies of old ciphertext cannot be decrypted with the
   old version through Vault.
4. Revoke the tokens that could call decrypt/encrypt (step 4) and review audit logs.
5. If the old key material itself may have left Vault (it cannot through the API unless
   `exportable=true` was set), treat data encrypted under the old version as exposed.

## 4. Revoke tokens and leases

Transit issues **no leases** — there is no per-operation `LEASE_ID` to renew or revoke. Revoke
the tokens that can use the key:

```bash
# Revoke the scoped token created in the walkthrough (by value).
vault token revoke "$TRANSIT_TOKEN"

# Or by accessor when you only recorded the accessor.
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<ACCESSOR>"

# Revoke every token issued by a role/prefix in one go.
vault token revoke -prefix "auth/approle/login/"
```

To stop a token without revoking it, remove its policy instead: edit the policy file and
`vault policy write transit-app policies/transit-app.hcl` (or `vault policy delete transit-app`).

## 5. Delete a key (irreversible)

Deleting a key makes every ciphertext encrypted with it permanently undecryptable. The API
refuses the delete unless `deletion_allowed=true` is set on the key's config first; reset it to
`false` again if you decide not to delete.

```bash
# 1. Allow deletion for this key.
vault write transit/keys/orders/config deletion_allowed=true
vault read transit/keys/orders | grep -E '^deletion_allowed\b'

# 2. Delete it. All versions of the key are destroyed.
vault delete transit/keys/orders

# 3. Confirm the key is gone.
vault list transit/keys
vault read transit/keys/orders 2>&1 || true
```

If you want to keep the key but stop it from ever being deleted, leave `deletion_allowed=false`
and make sure `transit-key-admin` is held only by the people who should be able to change it.

## 6. Disable the mount and remove policies

Disabling the mount destroys **all** keys on it; everything encrypted with those keys becomes
unrecoverable.

```bash
vault secrets disable transit/

vault policy delete transit-app
vault policy delete transit-key-admin
vault policy delete transit-datakey
```

## 7. Verification of removal

```bash
# Mount gone?
vault secrets list -format=json | grep -q '"transit/"' && echo "[FAIL] transit/ still present" || echo "[OK] transit/ mount disabled"

# Key gone? (Before disabling the mount you can check per key:)
vault list transit/keys 2>&1 || true

# Policies gone?
for p in transit-app transit-key-admin transit-datakey; do
  vault policy list | grep -qx "$p" && echo "[FAIL] policy $p still present" || echo "[OK] policy $p removed"
done

# Token gone? (Expect "invalid token" / permission denied.)
VAULT_TOKEN="$TRANSIT_TOKEN" vault token lookup 2>&1 || true
```

## 8. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because storage is in memory, all
transit keys, ciphertext, policies and tokens are discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR TRANSIT_TOKEN
rm -f /tmp/transit-app.token
```
