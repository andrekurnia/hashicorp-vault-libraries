# KV v2 — rotate, revoke and tear down

KV v2 values never expire on their own and reads create no leases. "Revocation" for KV
therefore means: **rotate the value** (write a new version), **destroy the versions that held
the old value**, **remove the metadata record**, and **revoke the tokens** that could read it.
Run the destructive commands deliberately with an operator token (`kv-admin` policy or root
on a throwaway dev server).

All examples assume the walkthrough in [`examples/basic/README.md`](examples/basic/README.md)
was run from `secrets/kv` with `VAULT_ADDR` and `VAULT_TOKEN` exported.

## 1. Rotate a stored value (planned rotation)

Rotation of a KV value is a new version. Always send `-cas=<current_version>` so a stale
writer cannot silently undo the rotation.

```bash
# Find the current version first.
vault kv metadata get -mount=secret -format=json app/config | grep '"current_version"'

# Replace the whole value (new version) with CAS protection.
vault kv put -mount=secret -cas=4 app/config \
  username="app" password="<NEW_APP_PASSWORD>" feature_flag="checkout-v2"

# Or merge only the rotated key.
vault kv patch -mount=secret -cas=5 app/config password="<NEW_APP_PASSWORD>"

# Verify: new current version, new created_time. (Metadata only, no values.)
vault kv metadata get -mount=secret app/config
```

If the stored value is a static credential for a system that can rotate it, change it **at the
source first** and then write the new value to KV, so readers never see a dead credential.

## 2. Revoke a leaked value (emergency)

Order matters: rotate at the source, overwrite KV, then permanently destroy every version that
contained the leaked value (including soft-deleted ones).

```bash
# 1. Rotate the credential at the source system (database, API provider, ...).
# 2. Overwrite KV so the latest version no longer contains it.
vault kv patch -mount=secret -cas=6 app/config password="<ROTATED_APP_PASSWORD>"

# 3. List every version and its state.
vault kv metadata get -format=json -mount=secret app/config | grep -E '"(version|destroyed|deletion_time)"'

# 4. Permanently destroy each version that held the leaked value.
vault kv destroy -mount=secret -versions=1,2,3,4,5,6 app/config

# 5. Confirm all of them are tombstones.
vault kv metadata get -mount=secret app/config
```

Destroy is irreversible: those versions can no longer be read or undeleted.

## 3. Shrink history and force expiry of old versions

```bash
# Keep only the 3 newest versions; older ones are trimmed on the next write.
vault kv metadata put -mount=secret -max-versions=3 app/config

# Delete versions 24h after they are created (applies to versions written from now on).
vault kv metadata put -mount=secret -delete-version-after="24h" app/config

# Write one more version so trimming/expiry runs and check the result.
vault kv patch -mount=secret app/config note="post-rotation"
vault kv metadata get -mount=secret app/config
```

## 4. Revoke tokens and leases

KV reads create **no leases**, so there is no per-read `LEASE_ID` to revoke and
`vault lease revoke` will not expire KV data. Revoke the credentials that could read the data:

```bash
# Revoke the scoped reader token created in the walkthrough (by value).
vault token revoke "$APP_TOKEN"

# Or revoke by accessor when you only recorded the accessor.
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<ACCESSOR>"

# Revoke every token issued by a role/prefix in one go.
vault token revoke -prefix "auth/approle/login/"
```

If an audit review shows a policy was over-broad, revoke its tokens, fix the policy
(`vault policy write ...`), then issue new tokens.

## 5. Remove keys, metadata and the mount

```bash
# Remove a single key with all its versions and metadata (irreversible).
vault kv metadata delete -mount=secret app/other

# Remove everything under secret/ by disabling the mount (all keys, versions, metadata).
vault secrets disable secret/

# Confirm the mount is gone and no key names remain.
vault secrets list
```

## 6. Remove policies

```bash
vault policy delete app-read-config
vault policy delete app-writer
vault policy delete kv-admin

vault policy list          # none of the three should be listed
```

Policies still attached to tokens stop taking effect as soon as they are deleted; existing
tokens keep only what their remaining policies allow.

## 7. Verification of removal

```bash
# Mount gone?
vault secrets list -format=json | grep -q '"secret/"' && echo "STILL PRESENT" || echo "[OK] secret/ mount removed"

# Metadata gone? (Expect an error: No value found / 404.)
vault kv metadata get -mount=secret app/config 2>&1 || true

# Policies gone?
for p in app-read-config app-writer kv-admin; do
  vault policy list | grep -qx "$p" && echo "[FAIL] policy $p still present" || echo "[OK] policy $p removed"
done

# Token gone? (Expect "invalid token" / permission denied.)
VAULT_TOKEN="$APP_TOKEN" vault token lookup 2>&1 || true
```

## 8. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because its storage is in memory,
all mounts, policies, secrets, tokens and the root token are discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR APP_TOKEN
rm -f /tmp/kv-reader.token
```
