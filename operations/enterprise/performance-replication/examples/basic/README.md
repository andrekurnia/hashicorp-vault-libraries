# Performance replication — basic two-cluster walkthrough (Vault Enterprise)

Ordered runbook for enabling Vault Enterprise performance replication between a primary and a read-serving secondary, proving the read/write/token model, restricting replication with a path filter, and (optionally) drilling a promotion.

> **Scope and safety:** these are templates for two real Vault Enterprise clusters. Nothing in this repository has been run against a live cluster. `sys/replication/performance/secondary/enable` **immediately wipes all data on the secondary**. Only one performance primary may be active; demote the original primary before promoting a secondary. Read the whole page before typing anything.

## Prerequisites

- Two Vault Enterprise clusters, both initialized and unsealed, with separate storage backends and different cluster IDs: a **primary** (cluster A) and a **performance secondary** (cluster B).
- Both clusters run Vault Enterprise with a license that lists Performance Replication (`vault read sys/license/status`). Secondaries must run the same Vault version or newer than the primary.
- Both clusters configured like `config/vault-replication.hcl` with reachable `api_addr` (8200) and `cluster_addr` (8201).
- Network reachability: secondary to primary on 8200 (wrapped-token activation) and both directions on 8201 (mTLS cluster traffic).
- The Enterprise `vault` CLI matching your cluster version, and `jq` (used to print field names without printing secret values).
- Root tokens on both clusters, or operator tokens bound to `policies/replication-operator.hcl` (written with `sudo` on exact paths).
- Note: `vault server -dev` is an in-memory, local development only single-node server. It can be used to read through the commands locally, but it is not a substitute for two configured clusters.

## Step 1 — Point the CLI at the primary

```bash
# Terminal A: primary cluster (cluster A)
export VAULT_ADDR="<PRIMARY_API_ADDR>"
export VAULT_CACERT="<CA_CERT_PATH>"
export VAULT_TOKEN="<PRIMARY_ROOT_TOKEN>"
export VAULT_NAMESPACE=""   # replication endpoints are called from the root namespace

vault status -format=json | jq '{initialized, sealed, version, cluster_name}'
vault read -format=json sys/license/status | jq '.data.features'
```

`initialized` must be `true`, `sealed` must be `false`, and the features list must include `Performance Replication`.

## Step 2 — Check the starting state on both clusters

```bash
# Primary: should report no performance mode yet
vault read sys/replication/performance/status || echo "performance replication not enabled yet (expected)"

# Secondary (second terminal, or after switching env vars):
#   export VAULT_ADDR="<SECONDARY_API_ADDR>"
#   export VAULT_TOKEN="<SECONDARY_ROOT_TOKEN>"
vault read sys/replication/performance/status || echo "performance replication not enabled yet (expected)"
```

## Step 3 — (Optional) Use the least-privilege operator policy

```bash
# On the primary (and again on the secondary with its own root token)
vault policy write replication-operator ../../policies/replication-operator.hcl
vault token create \
  -policy=replication-operator \
  -ttl=1h \
  -renewable=false \
  -display-name=perf-operator
export VAULT_TOKEN="<OPERATOR_TOKEN_FROM_OUTPUT>"
```

Explicit TTL: 1 hour, not renewable, so the sudo-capable operator token expires soon after the change window.

## Step 4 — Enable performance primary mode on cluster A

```bash
# Restricted endpoint: root token, or sudo on this exact path.
vault write -f sys/replication/performance/primary/enable

# Or send the JSON payload (optional primary_cluster_addr advertisement):
# vault write sys/replication/performance/primary/enable @../../config/perf-primary-enable.json
```

`config/enable-perf-primary.sh` performs the license check, enables the primary, and mints the wrapped activation token in one guarded step.

## Step 5 — Mint a wrapped activation token on the primary

```bash
# id is an operator-chosen label; ttl is the lifetime of the single-use wrapping token.
umask 077
vault write -format=json sys/replication/performance/primary/secondary-token \
  id="us-west" \
  ttl="30m" > perf-secondary-activation.wrap.json
chmod 600 perf-secondary-activation.wrap.json
```

The response holds the wrapping token under `wrap_info.token`. It is single-use and expires after `ttl` (30 minutes here). Deliver it out of band; delete the file after the secondary consumes it.

## Step 6 — Enable performance secondary mode on cluster B (destructive)

```bash
# Terminal B: secondary cluster (cluster B)
export VAULT_ADDR="<SECONDARY_API_ADDR>"
export VAULT_CACERT="<CA_CERT_PATH>"
export VAULT_TOKEN="<SECONDARY_ROOT_TOKEN>"
export VAULT_NAMESPACE=""

# DESTRUCTIVE: wipes all data on this cluster. Confirm it is a dedicated secondary first.
vault write sys/replication/performance/secondary/enable \
  token="<WRAPPING_TOKEN>" \
  primary_api_addr="<PRIMARY_API_ADDR>" \
  ca_file="<CA_CERT_PATH>"

rm -f perf-secondary-activation.wrap.json
```

`<WRAPPING_TOKEN>` is the `wrap_info.token` value from Step 5. `config/enable-perf-secondary.sh` wraps this with a confirmation prompt and reads the token from the file without printing it.

## Step 7 — Verify the replication link on both clusters

```bash
# On the primary
vault read sys/replication/performance/status \
  | grep -E 'mode|state|known_secondaries|last_performance_wal|connection_status'

# On the secondary
vault read sys/replication/performance/status \
  | grep -E 'mode|state|connection_state|last_remote_wal|secondary_id'
```

Expected: primary shows `mode: primary`, `state: running`, the secondary under `known_secondaries` with `connection_status: connected`; the secondary shows `mode: secondary`, `state: stream-wals`, `connection_state: ready`. Keep the secondary's own `secondary_id` value (it is the cluster ID used for path filters in Step 9).

## Step 8 — Prove the read/write/token model

### 8a. Seed a shared KV v2 mount on the primary (explicit TTLs on the mount)

```bash
# On the PRIMARY
vault secrets enable -path=secret -version=2 \
  -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/

vault kv put secret/app/config \
  username="<APP_USERNAME>" \
  password="<APP_PASSWORD>"

# Print only the field names, never the values
vault kv get -format=json secret/app/config | jq '.data.data | keys'
```

### 8b. Read the replicated secret on the secondary

```bash
# On the SECONDARY: reads are served locally from replicated data
vault kv get -format=json secret/app/config | jq '.data.data | keys'
```

If the read is momentarily empty, replication has not caught up yet (it is asynchronous); compare `last_remote_wal` with the primary's `last_performance_wal` and retry.

### 8c. Write through the secondary (forwarded to the primary)

```bash
# On the SECONDARY: this write is forwarded transparently to the primary
vault kv patch secret/app/config rotated_at="<TIMESTAMP_PLACEHOLDER>"

# Verify on the PRIMARY that the forwarded write arrived
vault kv get -format=json secret/app/config | jq '.data.metadata.version'
```

### 8d. Show that tokens are cluster-local

```bash
# On the SECONDARY: create a short-lived token with an explicit TTL
vault token create -policy=default -ttl=30m -renewable=false -display-name=perf-demo

# Use that token on the SECONDARY (works) ...
VAULT_TOKEN="<SECONDARY_TOKEN>" vault token lookup -format=json | jq '{policies: .data.policies, ttl: .data.ttl}'

# ... and on the PRIMARY (fails: tokens stay on the cluster that issued them)
VAULT_ADDR="<PRIMARY_API_ADDR>" VAULT_TOKEN="<SECONDARY_TOKEN>" vault token lookup || echo "expected: token not valid on the primary"
```

### 8e. Show that local mounts stay local

```bash
# On the SECONDARY: a local mount with explicit TTLs
vault secrets enable -local -path=local-kv -version=2 \
  -default-lease-ttl=1h -max-lease-ttl=24h kv
vault kv put local-kv/demo note="<NOTE_PLACEHOLDER>"

# On the PRIMARY: local-kv does not exist (local mounts do not replicate to performance secondaries)
vault secrets list -format=json | jq -r 'keys[]' | grep -q '^local-kv/$' \
  && echo "unexpected" || echo "expected: local-kv exists only on the secondary"
```

Local mounts still replicate to DR secondaries. Give local mounts paths that no shared mount uses; a shared mount colliding with a local mount path stops replication on that secondary.

## Step 9 — Restrict replication with a path filter (optional but recommended)

Path filters are keyed by the secondary's **cluster ID** (`secondary_id` from Step 7), not by the `id` label you chose in Step 5. All filter endpoints are restricted and require `sudo`. The payload in `config/paths-filter.json` uses `allow` mode with `["secret/", "payments-kv/"]`.

```bash
# On the PRIMARY: set the filter for this secondary cluster ID
export SECONDARY_CLUSTER_ID="<SECONDARY_CLUSTER_ID>"
vault write "sys/replication/performance/primary/paths-filter/${SECONDARY_CLUSTER_ID}" \
  @../../config/paths-filter.json

# Read back the configured filter and the dynamically generated filter
vault read "sys/replication/performance/primary/paths-filter/${SECONDARY_CLUSTER_ID}"
vault read "sys/replication/performance/primary/dynamic-filter/${SECONDARY_CLUSTER_ID}"

# On the SECONDARY: confirm the dynamic filter that applies locally
vault read "sys/replication/performance/secondary/dynamic-filter/${SECONDARY_CLUSTER_ID}"
```

`allow` mode replicates only the listed mounts; `deny` mode excludes the listed mounts. Removing the filter with `vault delete` on the same path restores default behavior. Note that filters change which mounts replicate — local-kv is local regardless, and `payments-kv/` is listed as an example of a second shared mount you may or may not have.

## Step 10 — (Optional drill) Promote the secondary

Only do this in a change window. Remember: only one performance primary at a time, and clients must re-authenticate on the new primary.

```bash
# 1. On the PRIMARY: demote it first (restricted endpoint: root or sudo)
vault write -f sys/replication/performance/primary/demote

# 2. On the SECONDARY: promote it (restricted endpoint: no dr_operation_token needed)
vault write -f sys/replication/performance/secondary/promote
vault read sys/replication/performance/status | grep -E 'mode|state'

# 3. On the promoted cluster: existing secondary-issued tokens still work here;
#    clients authenticated to the old primary must authenticate again.
vault token lookup -format=json | jq '{display_name: .data.display_name, policies: .data.policies}'
```

Re-point any other performance secondaries at the new primary using cluster addresses (mutually exclusive with `token`):

```bash
# On each OTHER secondary (restricted endpoint: root or sudo)
vault write sys/replication/performance/secondary/update-primary \
  update_primary_addrs='["<NEW_PRIMARY_CLUSTER_ADDR>"]'
```

If you instead re-tokenize a secondary with `update-primary token="<WRAPPING_TOKEN>"`, its path filter must be re-created afterwards under the new secondary cluster ID.

Clean up demo artefacts when finished:

```bash
# On the SECONDARY
vault secrets disable local-kv/
# On whichever cluster is primary
vault secrets disable secret/
vault policy delete replication-operator
```

## Step 11 — Run the read-only verification script

```bash
# From this directory, with VAULT_ADDR / VAULT_TOKEN pointing at a cluster
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) only reads health, license, replication status, and token capabilities. It never writes, never promotes, and never prints a token or key. Run it once against the primary and once against the secondary.

## Step 12 — Rotate, revoke, or tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md) for activation-token rotation, `revoke-secondary`, disabling replication, deleting path filters, and removing policies.

## What just happened

- **Reads scale, writes forward.** Replicated KV reads and `transit` operations run on the secondary from replicated data; writes to replicated data are forwarded to the primary.
- **Tokens and leases are local.** A token created on the secondary is invalid on the primary (and vice versa). After a promotion, clients must authenticate on the new primary; only tokens issued by the promoted cluster keep working there.
- **Activation tokens are short-lived.** The wrapping token from Step 5 expires after `ttl=30m` and is single-use; it grants full access to replicated data, so treat it like a root token.
- **Path filters are keyed to a cluster ID and must be re-applied after re-tokenizing.** If a secondary is re-pointed with a new activation token via `update-primary`, recreate its `paths-filter/:id`.
- **Local mounts are local.** `-local` mounts do not replicate to performance secondaries (they do replicate to DR secondaries), and their paths must not collide with shared mounts.
- **Blast radius of promotion.** Demote the old primary first; two primaries can lose data when reconnected. Secondaries whose connection is down lose the ability to write replicated data but keep serving reads and local operations.

## Version notes to confirm before production

- `update_primary_addrs`, `paths-filter/:id`, `dynamic-filter/:id`, and the `replication` tuning stanza are documented for current Vault Enterprise releases; check `vault read sys/replication/performance/status` and your version's API docs for field availability.
- Path filter IDs must be the secondary cluster ID as reported in `secondary_id`; older guides that used an arbitrary label do not work.
- Automated integrated storage snapshots and local mounts are not replicated to performance secondaries; configure snapshots on each cluster independently.
