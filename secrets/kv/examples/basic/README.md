# KV v2 — basic runnable walkthrough

Ordered walkthrough for the KV v2 engine: mount, write version 1, read it, bound history
with metadata, update with CAS, patch, read an old version, soft delete / undelete / destroy,
roll back, list, then apply the least-privilege policies from [`../../policies/`](../../policies/)
and test them with a short-lived scoped token.

> **Environment:** every command below runs against a **fresh `vault server -dev` — in-memory,
> local development only**. Storage, tokens, policies and the root token live in RAM and vanish
> when the process stops. Never use `-dev` for anything real; for production follow
> [`../../../operations/raft-ha/README.md`](../../../../operations/raft-ha/README.md) (if present in
> your checkout) and keep the same command sequence.

## 0. Start the lab server

Two terminals. Terminal A:

```bash
# In-memory, local development only: data is discarded when this process exits.
vault server -dev -dev-root-token-id="<DEV_ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

Terminal B (every command from here on):

```bash
export VAULT_ADDR="http://127.0.0.1:8200"   # the local dev server only
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
vault status                                 # initialized, unsealed, version 1.15+
cd secrets/kv                                # run the remaining commands from this folder
```

## 1. Mount KV v2 and tune the mount

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets list -detailed | awk 'NR==1 || /^secret\//'
```

The mount TTLs are explicit for consistency with every other mount, but **KV v2 does not issue
leases**: they do not make stored values expire. Data lifetime is controlled in step 4.

## 2. Write version 1

```bash
vault kv put -mount=secret app/config \
  username="app" password="changeme" feature_flag="off"

vault kv metadata get -mount=secret app/config | head -n 12
```

`password="changeme"` is a placeholder. In a real workflow the value would be a real static
credential that you intend to rotate to a dynamic engine later.

## 3. Read it back

```bash
vault kv get -mount=secret app/config
vault kv get -mount=secret -field=feature_flag app/config    # single field, v1 of the key
```

## 4. Bound the version history (metadata)

```bash
# Keep at most 10 versions and auto-delete versions 72h after they were created.
vault kv metadata put -mount=secret -max-versions=10 -delete-version-after="72h" app/config

# Attach non-secret custom metadata (owner, ticket) for humans and automation.
vault kv metadata put -mount=secret -custom-metadata=owner=payments-team -custom-metadata=ticket=CHG-0000 app/config

# Force every future write of this key to carry -cas=N.
vault kv metadata put -mount=secret -cas-required app/config

vault kv metadata get -mount=secret app/config
```

Note: `delete-version-after` and `max-versions` only govern versions written from now on;
already-existing versions are not retroactively aged out until a new write happens.

## 5. Update: `put` replaces, `patch` merges, both take `-cas`

```bash
# put writes a whole new version (version 2). CAS 1 == current version, so it succeeds.
vault kv put -mount=secret -cas=1 app/config \
  username="app" password="<APP_PASSWORD>" feature_flag="off"

# patch merges only the named keys into version 3.
vault kv patch -mount=secret -cas=2 app/config feature_flag="checkout-v2"

# Prove CAS works: a stale -cas=1 is rejected.
vault kv put -mount=secret -cas=1 app/config username="app" password="<APP_PASSWORD>" || echo "CAS mismatch rejected as expected"

# Read a specific old version.
vault kv get -mount=secret -version=1 -field=feature_flag app/config   # -> off
```

## 6. Soft delete, undelete, destroy

```bash
vault kv delete -mount=secret -versions=1 app/config       # soft delete version 1
vault kv get -mount=secret -version=1 app/config || echo "version 1 is deleted (data still stored)"
vault kv undelete -mount=secret -versions=1 app/config     # restore it
vault kv get -mount=secret -version=1 -field=feature_flag app/config   # readable again

vault kv destroy -mount=secret -versions=1 app/config      # permanent, irreversible
vault kv metadata get -mount=secret app/config             # version 1 now shows destroyed=true
vault kv get -mount=secret -version=1 app/config || echo "version 1 destroyed for good"
```

Soft delete is a flag, not erasure. Destroy is the only way to erase a version's data.

## 7. Roll back to an earlier version

```bash
# Copies version 2's data into a brand-new version (here: version 4).
vault kv rollback -mount=secret -version=2 app/config
vault kv metadata get -mount=secret app/config
```

Rollback is a new write, so history is preserved and the rolled-back content is a fresh version.

## 8. List key names (never values)

```bash
vault kv list -mount=secret app
```

## 9. Apply the policies and test with a scoped token

```bash
vault policy write app-read-config policies/app-read-config.hcl
vault policy write app-writer      policies/app-writer.hcl
vault policy write kv-admin        policies/kv-admin.hcl

vault token create -policy=app-read-config -ttl=15m -display-name=kv-reader -field=token > /tmp/kv-reader.token
export APP_TOKEN="$(cat /tmp/kv-reader.token)"

VAULT_TOKEN="$APP_TOKEN" vault kv get -mount=secret -field=feature_flag app/config   # allowed
VAULT_TOKEN="$APP_TOKEN" vault kv list -mount=secret app                            # allowed
VAULT_TOKEN="$APP_TOKEN" vault kv put -mount=secret app/config feature_flag="x"     # denied
VAULT_TOKEN="$APP_TOKEN" vault token capabilities secret/data/app/config            # [read]
VAULT_TOKEN="$APP_TOKEN" vault token capabilities secret/data/app/other             # [deny]
```

## 10. Optional: the same calls over the API

The `config/` folder carries the JSON payloads for the raw HTTP API; run from `secrets/kv`:

```bash
# Engine-wide defaults (equivalent to `-max-versions=10 -delete-version-after=72h` at mount level).
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST \
  -d @config/kv-engine-config.json "$VAULT_ADDR/v1/secret/config"

# Write via the data route; options.cas=0 requires that the key does not exist yet.
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST \
  -d @config/kv-put-request.json "$VAULT_ADDR/v1/secret/data/app/other"

# Per-key metadata (versions, custom metadata) — returns metadata only, never values.
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST \
  -d @config/kv-metadata-request.json "$VAULT_ADDR/v1/secret/metadata/app/other"
```

## 11. Verify, rotate and tear down

```bash
bash verify.sh                      # read-only: mounts, metadata, policies, capabilities
```

- Rotation, revocation of tokens, version destruction and full teardown:
  [`../../rotate-revoke.md`](../../rotate-revoke.md)
- Read-only checks of the finished lab: [`../../verify.sh`](../../verify.sh)

## Optional: Terraform equivalent

[`../../config/kv.tf`](../../config/kv.tf) provisions the mount (`default_lease_ttl_seconds=3600`,
`max_lease_ttl_seconds=86400`), engine defaults (`max_versions=10`, `delete_version_after=72h`),
one versioned secret with `cas = 1` and the read-only + writer policies.

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
export TF_VAR_vault_addr="$VAULT_ADDR"
export TF_VAR_app_password="<APP_PASSWORD>"
terraform init && terraform apply
```

## What just happened

1. **Mount + tune** — KV v2 mounted at `secret/`; the TTL flags are documentation, not an
   expiry mechanism for KV data.
2. **Versions** — every `put`, `patch` and `rollback` created a new numbered version; the old
   ones stayed readable with `-version=N` until destroyed or aged out.
3. **CAS** — `-cas=N` (and `-cas-required` on the key) made writes conditional on the current
   version, so the stale write in step 5 was rejected instead of silently clobbering version 2.
4. **Metadata** — `max_versions=10` and `delete_version_after=72h` bound history; custom
   metadata carried ownership hints without exposing values.
5. **Soft delete vs destroy** — `delete` only flagged version 1 (undelete restored it);
   `destroy` erased its data permanently and left a `destroyed=true` tombstone.
6. **Rollback** — re-wrote version 2's content as a new version; nothing was lost from history.
7. **Policies** — KV v2 policy paths are split (`data/`, `metadata/`, `delete/`, `undelete/`,
   `destroy/`); the scoped reader token could read one key and list names, and nothing else.
8. **No leases** — nothing in this walkthrough produced a lease; revocation for KV is about
   destroying versions, deleting metadata and revoking the tokens that read them.
