# KV v2 (Key/Value) — versioned static secrets with CAS, soft delete and metadata

`secrets/kv/` covers the KV version 2 secrets engine: how to mount it, write and read
versioned secrets, use check-and-set (CAS), keep version history bounded, soft delete vs
permanently destroy versions, and how to write least-privilege policies for the five KV v2
path families (`data/`, `metadata/`, `delete/`, `undelete/`, `destroy/`).

- **Edition:** Vault Community Edition (OSS). No Enterprise features are required.
- **Minimum Vault version:** 1.15+ for every command shown (KV v2 exists since Vault 0.10;
  `vault kv patch` needs 1.0+; the `-mount` flag syntax needs 1.11+; `custom_metadata` and
  `delete_version_after` need 1.9+).
- **Policies:** [`policies/`](policies/) · **Walkthrough:** [`examples/basic/README.md`](examples/basic/README.md)
- **Config payloads:** [`config/`](config/) · **Verify:** [`verify.sh`](verify.sh) · **Rotate/revoke:** [`rotate-revoke.md`](rotate-revoke.md)

## What it is

KV v2 is a **generic key/value store** mounted at a path (the examples use `secret/`). Each
write to `secret/app/config` creates a **new numbered version** of that key; older versions
stay readable until you delete, destroy or age them out. Every key also has a **metadata**
record (current version, max versions, `delete_version_after`, custom metadata) and every
version carries flags (`created_time`, `deletion_time`, `destroyed`).

KV v2 is the engine behind `vault kv put/get/patch/delete/undelete/destroy/metadata/rollback`.
It does **not** generate credentials, does **not** encrypt/decrypt on request and does
**not** issue leases. It stores what you put in it, under Vault's barrier encryption.

## When to use it / When NOT to use it

**Use KV v2 for**

- Static, non-dynamic configuration an application reads at boot (feature flags, endpoints,
  non-rotating usernames, public certificate bundles, tenant config).
- Bootstrap values that have no better engine yet, while you migrate to dynamic secrets.
- Versioned config with an audit trail: who changed what, when, and the ability to read an
  older version or roll back.
- Values you want to hand to workloads through Agent/Operator/CSI templates (see
  [`integrations/`](../../integrations/vault-secrets-operator/README.md)).

**Do NOT use KV v2 for**

- **Database or cloud credentials** — use [`secrets/database/`](../database/README.md),
  [`secrets/aws/`](../aws/README.md), [`secrets/azure/`](../azure/README.md) or
  [`secrets/gcp/`](../gcp/README.md) to get short-lived, auto-expiring credentials.
- **Encryption / signing as a service** — use [`secrets/transit/`](../transit/README.md);
  never ship a long-lived encryption key out of Vault when transit can keep it inside.
- **TLS certificates and private keys issued by Vault** — use
  [`secrets/pki/`](../pki/README.md), which gives short-lived certificates with revocation.
- **Anything that must expire automatically** — KV has no leases. A KV value lives until
  someone overwrites, deletes, destroys or ages it out via `delete_version_after`.
- **Unseal keys, root tokens or recovery material** — those never belong in KV.

## How it works

```
        app / operator                        Vault (mount: secret/, KV v2)
   vault kv put secret/app/config  ──►  POST   secret/data/app/config     ──► version N+1
   vault kv get secret/app/config  ◄──  GET    secret/data/app/config          (latest or ?version=N)
   vault kv patch secret/app/config ──► PATCH  secret/data/app/config          (merge keys, CAS aware)
   vault kv delete -versions=1     ──►  POST   secret/delete/app/config        (soft delete)
   vault kv undelete -versions=1   ──►  POST   secret/undelete/app/config      (restore soft-deleted)
   vault kv destroy -versions=1    ──►  PUT    secret/destroy/app/config       (permanent, irreversible)
   vault kv metadata get           ──►  GET    secret/metadata/app/config      (versions, flags, custom metadata)
   vault kv list secret/app        ──►  LIST   secret/metadata/app             (key names only, never values)
```

| CLI command | API path (mount `secret`) | Policy path you must grant |
|---|---|---|
| `vault kv put` / `vault kv patch` | `POST`/`PATCH secret/data/<key>` | `secret/data/<key>` (`create`/`update`/`patch`) |
| `vault kv get` | `GET secret/data/<key>?version=N` | `secret/data/<key>` (`read`) |
| `vault kv metadata get` | `GET secret/metadata/<key>` | `secret/metadata/<key>` (`read`) |
| `vault kv metadata put` | `POST/PATCH secret/metadata/<key>` | `secret/metadata/<key>` (`update`/`patch`) |
| `vault kv metadata delete` | `DELETE secret/metadata/<key>` | `secret/metadata/<key>` (`delete`) |
| `vault kv list secret/app` | `LIST secret/metadata/app` | `secret/metadata/app` (`list`) |
| `vault kv delete -versions=N` | `POST secret/delete/<key>` | `secret/delete/<key>` (`update`) |
| `vault kv undelete -versions=N` | `POST secret/undelete/<key>` | `secret/undelete/<key>` (`update`) |
| `vault kv destroy -versions=N` | `PUT secret/destroy/<key>` | `secret/destroy/<key>` (`update`) |
| `vault kv rollback -version=N` | writes version N's data as a new version | `secret/data/<key>` (`create`/`update`) |

**Version numbers** increase by one on every write (`put`, `patch`, `rollback`). A version
is in exactly one of four states:

1. **Alive** — readable via `vault kv get -version=N`.
2. **Soft-deleted** — `vault kv delete -versions=N` sets `deletion_time`; the data is still
   in storage and can be restored with `vault kv undelete -versions=N`.
3. **Destroyed** — `vault kv destroy -versions=N` erases the version's data permanently;
   it can never be read or undeleted again. The version number stays in the metadata as a
   tombstone (`destroyed: true`).
4. **Gone from history** — trimmed when the key exceeds `max_versions` or a version is
   older than `delete_version_after` (evaluated on each new write and by the metadata
   defaults). Soft delete is NOT deletion: a soft-deleted version still counts toward
   `max_versions` and can still be read by anyone with `read` on `data/` **and** the
   version number — destroy it if it held a real secret.

**Check-and-set (CAS).** Every write can carry `options.cas` (`vault kv put -cas=N`,
`vault kv patch -cas=N`). The write succeeds only if `N` equals the key's current version
(or `0` when the key does not exist yet). `-cas` on `put`/`patch` only helps if callers
actually send it; set `cas_required=true` (per key via `vault kv metadata put -cas-required`,
or engine-wide) to reject writes without it. CAS prevents two writers from silently
overwriting each other.

**Leases and TTLs.** KV v2 creates **no leases**: `vault kv get` returns no `lease_id`, and
`vault lease revoke` cannot expire a KV value. You still tune the mount
(`vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/`) like every other
mount — it is harmless, keeps `vault secrets list -detailed` uniform, and documents intent
— but the lease TTLs do not limit how long KV data lives. The only TTL-like controls are
`max_versions` and `delete_version_after`.

## Prerequisites

- Vault OSS 1.15+ (`vault version`) on `PATH`; `jq` optional for parsing JSON output.
- A dev server is enough for the walkthrough:
  `vault server -dev -dev-listen-address="127.0.0.1:8200"` — **in-memory, local development only**.
  Data, tokens and policies vanish when the process exits. Never point these examples at a real cluster.
- Shell variables exported in your working shell (placeholders only):

```bash
export VAULT_ADDR="<VAULT_ADDR>"     # e.g. http://127.0.0.1:8200 for the local dev server only
export VAULT_TOKEN="<TOKEN>"         # the dev root token for a throwaway server; never commit a real token
```

- For the API examples in `config/`: `curl` (and optionally `jq`).

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). Summary:

```bash
# 1. Mount KV v2 and tune the mount (TTLs are conventional; KV data does not expire).
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/

# 2. Write version 1 with placeholder values only.
vault kv put secret/app/config username="app" password="changeme" feature_flag="off"

# 3. Read it back (latest, or a specific version) and inspect metadata.
vault kv get -mount=secret -field=feature_flag app/config
vault kv get -mount=secret -version=1 app/config
vault kv metadata get -mount=secret app/config

# 4. Bound history per key: keep 10 versions, auto-delete versions after 72h, require CAS.
vault kv metadata put -mount=secret -max-versions=10 -delete-version-after="72h" app/config
vault kv metadata put -mount=secret -cas-required app/config

# 5. Update: put replaces the whole version (now with -cas=<current_version>).
vault kv put -mount=secret -cas=1 app/config username="app" password="<APP_PASSWORD>" feature_flag="on"
#    patch merges only the named keys into a new version.
vault kv patch -mount=secret -cas=2 app/config feature_flag="checkout-v2"

# 6. Soft delete, undelete, then permanently destroy one version.
vault kv delete -mount=secret -versions=1 app/config
vault kv get -mount=secret -version=1 app/config          # n/a: deleted, data still stored
vault kv undelete -mount=secret -versions=1 app/config
vault kv destroy -mount=secret -versions=1 app/config      # irreversible
vault kv metadata get -mount=secret app/config             # version 1 now shows destroyed=true

# 7. Roll back: copy an old version's data into a brand-new version.
vault kv rollback -mount=secret -version=2 app/config

# 8. List key names only (never values).
vault kv list -mount=secret app
```

API equivalents (the same routes the CLI calls) with payload files from [`config/`](config/):

```bash
# Enable engine-wide limits: keep 10 versions, delete after 72h, CAS optional.
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST \
  -d @config/kv-engine-config.json "$VAULT_ADDR/v1/secret/config"

# Write version 1 via the API with an explicit CAS guard (options.cas = 0 means "must not exist").
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST \
  -d @config/kv-put-request.json "$VAULT_ADDR/v1/secret/data/app/config"

# Read metadata only (version history, custom metadata, no secret values).
curl -s -H "X-Vault-Token: $VAULT_TOKEN" "$VAULT_ADDR/v1/secret/metadata/app/config"
```

Policies ([`policies/`](policies/)), each commented line by line:

- [`policies/app-read-config.hcl`](policies/app-read-config.hcl) — one app reads one secret and can list key names.
- [`policies/app-writer.hcl`](policies/app-writer.hcl) — a service owns secrets under `app/`: read, create, update, patch + metadata read/list.
- [`policies/kv-admin.hcl`](policies/kv-admin.hcl) — operator lifecycle policy: metadata, soft delete, undelete, destroy (no secret values).

```bash
vault policy write app-read-config policies/app-read-config.hcl
vault policy write app-writer      policies/app-writer.hcl
vault policy write kv-admin        policies/kv-admin.hcl

# Issue a short-lived scoped token and check what it may do.
vault token create -policy=app-read-config -ttl=15m -display-name=kv-reader -field=token > /tmp/kv-token
VAULT_TOKEN="$(cat /tmp/kv-token)" vault token capabilities secret/data/app/config   # [read]
VAULT_TOKEN="$(cat /tmp/kv-token)" vault token capabilities secret/data/app/other    # [deny]
```

## Verification

Read-only checks (never print values):

```bash
vault secrets list -detailed | awk 'NR==1 || /^secret\//'      # plugin kv, version 2, default/max TTL
vault kv metadata get -mount=secret app/config                 # current_version, max_versions, delete_version_after, version flags
vault kv list -mount=secret app                                # key names only
vault token capabilities secret/data/app/config                # [read] or [deny] for the current token
```

Expected shape: `vault kv metadata get` prints a metadata table (`cas_required`, `current_version`,
`max_versions`, `delete_version_after`, `custom_metadata`) followed by one block per retained
version with `created_time`, `deletion_time` (`n/a` when alive) and `destroyed` (`false`/`true`).

Run the automated checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

## Rotation and revocation

- **Rotate a KV value** by writing a new version (`vault kv put -cas=<N>` or `vault kv patch`).
  Consumers that read "latest" pick it up on their next read; pinning a version requires a
  deliberate `-version=N` or a restart of the consumer's cache.
- **Bound the blast radius of old versions** with
  `vault kv metadata put -max-versions=10 -delete-version-after="72h"`. `delete-version-after`
  only applies to versions written after the change.
- **Revoke a leaked value**: overwrite the key with a new value, then
  `vault kv destroy -versions=<n>` every version that contained it and verify with
  `vault kv metadata get`. Destroy is permanent — the data cannot be undeleted.
- **Remove a key entirely**: `vault kv metadata delete secret/app/config` removes all versions
  and the metadata record. Disabling the mount (`vault secrets disable secret/`) removes everything.
- **Leases do not apply**: KV reads produce no lease, so there is nothing to renew or revoke
  per read. Tokens and dynamic-secret leases are still revoked with `vault lease revoke` /
  `vault token revoke`.
- **Decommission**: remove policies (`vault policy delete`) and revoke tokens that held them.

Exact commands, including lease/token revocation and teardown, are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `permission denied` on `vault kv get secret/app/config` | Policy grants `secret/app/config` (KV v1 shape) instead of `secret/data/app/config`. | Grant `secret/data/app/config`; check with `vault token capabilities secret/data/app/config`. |
| `vault kv list secret/app` → `permission denied` | No `list` on `secret/metadata/app` (the `data/` grant does not allow listing). | Add `path "secret/metadata/app" { capabilities = ["list"] }`. |
| `check-and-set parameter did not match the current version` | `-cas=N` used a stale version (someone else wrote version N+1), or `cas_required=true` and `-cas` was omitted. | Re-read metadata, then retry with the current version; for scripts prefer `vault kv patch -cas=<current>`. |
| `vault kv get` says `No value found at secret/data/app/config` | The latest version was soft-deleted or destroyed. | `vault kv metadata get` to see which version is alive; `vault kv undelete -versions=N` for soft-deleted versions; destroyed versions cannot be recovered. |
| After `vault kv put`, keys written earlier disappeared | `put` replaces the entire version; it is not a merge. | Use `vault kv patch` for partial updates, or send every key on `put`. |
| A `vault kv patch` fails with `patch` not permitted | Policy has `update` but not `patch` on `secret/data/...`. | Add `"patch"` to the capabilities on the data path. |
| Old versions are not removed after setting `delete-version-after` | The setting only applies to versions written after the metadata change; the per-key value is capped by the engine value. | Write a new version after the change; check the engine setting via `GET /v1/secret/config`. |
| `vault kv rollback` unknown flag / subcommand | Older Vault CLI. | Upgrade the CLI to 1.15+ or re-write the old values with `vault kv put`. |

## Security notes

- **Deny by default, one policy per workload.** Split read (`data/` read + `metadata/` list),
  write (`data/` create/update/patch + `metadata/` read) and lifecycle (`metadata/`,
  `delete/`, `undelete/`, `destroy/`) grants. The three policies in [`policies/`](policies/)
  are a starting template.
- **KV v2 is not a secret-zero vault.** Do not store root tokens, unseal shares, recovery
  keys or long-lived cloud admin keys in KV. Prefer dynamic secrets everywhere
  ([`secrets/database/`](../database/README.md) is the canonical example).
- **Soft delete is not revocation.** A soft-deleted version is still readable with its
  version number. For real revocation, destroy the version and rotate the underlying
  credential (the value KV held is a static credential someone else must change).
- **Use CAS in automation.** Set `cas_required` on keys that CI/CD writes so a stale pipeline
  cannot silently roll back another team's change.
- **Keep custom metadata free of secrets.** `custom_metadata` is returned by metadata reads
  and by list-style tooling; use it for owner, ticket and rotation hints only.
- **Audit devices hash values, not paths.** Enable audit before writing real values
  ([`operations/audit/`](../../operations/audit/README.md)); audit logs still reveal which
  keys are accessed and how often.
- **Short-lived tokens.** KV reads do not expire, so the token TTL is your only per-session
  bound: 15 minutes for a config read is plenty (`vault token create -ttl=15m -policy=...`).

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verify: [`verify.sh`](verify.sh) · Rotate/revoke: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling engines: [`secrets/transit/`](../transit/README.md) (encryption as a service),
  [`secrets/database/`](../database/README.md) (dynamic credentials),
  [`secrets/pki/`](../pki/README.md) (short-lived certificates),
  [`secrets/ssh/`](../ssh/README.md), [`secrets/totp/`](../totp/README.md)
- Foundations: [`vault-core/`](../../vault-core/README.md) (tokens, leases, policy language)
- Delivery: [`integrations/vault-agent/`](../../integrations/vault-agent/README.md),
  [`integrations/vault-secrets-operator/`](../../integrations/vault-secrets-operator/README.md),
  [`integrations/csi-provider/`](../../integrations/csi-provider/README.md)
- Use cases: [C1.1 KV v2 versioned secrets with CAS](../../use-cases/common/C1.1-kv-v2-versioned-secrets-cas.md),
  [C1.14 lease renew and revoke](../../use-cases/common/C1.14-lease-renew-revoke-basics.md),
  [M1.11 automated rotation for static roles and KV](../../use-cases/mid/M1.11-automated-rotation-static-roles-kv.md),
  [M1.8 policy architecture](../../use-cases/mid/M1.8-policy-architecture-templated.md)
- Enterprise-only capabilities that are **not** part of this folder are listed in
  [`vault-core/`](../../vault-core/README.md) under Enterprise notes.
