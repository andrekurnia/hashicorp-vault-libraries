# DR replication — basic two-cluster walkthrough (Vault Enterprise)

Ordered runbook for enabling Vault Enterprise DR replication between two clusters you own, verifying the link, and (optionally) running a promotion drill.

> **Scope and safety:** these are templates for two real Vault Enterprise clusters. Nothing in this repository has been run against a live cluster. `sys/replication/dr/secondary/enable` **immediately wipes all data on the secondary**, and `sys/replication/dr/secondary/promote` can lose the last writes of the old primary if used carelessly. Read the whole page before typing anything.

## Prerequisites

- Two Vault Enterprise clusters, both initialized and unsealed, with separate storage backends and different cluster IDs. Call them **primary** (cluster A) and **secondary** (cluster B).
- Both clusters run Vault Enterprise with a license that lists DR Replication (`vault read sys/license/status`). Secondaries must run the same Vault version or newer than the primary.
- Both clusters configured like `config/vault-replication.hcl`: a reachable `api_addr` (8200), `cluster_addr` (8201), and listener cluster address.
- Network reachability: secondary to primary on 8200 (for wrapped-token activation) and both directions on 8201 (mTLS cluster traffic).
- The `vault` CLI (Enterprise binary, version matching your clusters), `jq` optional for parsing JSON.
- Root tokens for both clusters, or operator tokens bound to `policies/replication-operator.hcl` (written with `sudo` on exact paths).
- A threshold of unseal keys (Shamir) or recovery keys (auto-unseal) held by separate people, for the optional promotion drill.
- Note: `vault server -dev` is an in-memory, local development only server. You can use it to read through the enable/status commands, but it is not a substitute for two properly configured clusters, and real DR requires the topology above.

## Step 1 — Point the CLI at the primary

```bash
# Terminal A: primary cluster (cluster A)
export VAULT_ADDR="<PRIMARY_API_ADDR>"
export VAULT_CACERT="<CA_CERT_PATH>"
export VAULT_TOKEN="<PRIMARY_ROOT_TOKEN>"
export VAULT_NAMESPACE=""   # DR replication endpoints are called from the root namespace

vault status -format=json | jq '{initialized, sealed, version, cluster_name}'
vault read -format=json sys/license/status | jq '.data.features'
```

`initialized` must be `true`, `sealed` must be `false`, and the feature list must include `DR Replication`.

## Step 2 — Check the starting state on both clusters

```bash
# Primary: should report no DR mode yet
vault read sys/replication/dr/status || echo "DR not enabled yet (expected)"

# Secondary (run from a second terminal or after switching env vars):
#   export VAULT_ADDR="<SECONDARY_API_ADDR>"
#   export VAULT_TOKEN="<SECONDARY_ROOT_TOKEN>"
vault read sys/replication/dr/status || echo "DR not enabled yet (expected)"
```

## Step 3 — (Optional) Use the least-privilege operator policy

If you do not want to use root tokens for replication operations, write the policy and create a short-lived operator token on each cluster. Explicit TTL: 1 hour, not renewable, so it expires quickly after the change window.

```bash
# On the primary (and again on the secondary with its own root token)
vault policy write replication-operator ../../policies/replication-operator.hcl
vault token create \
  -policy=replication-operator \
  -ttl=1h \
  -renewable=false \
  -display-name=dr-operator
export VAULT_TOKEN="<OPERATOR_TOKEN_FROM_OUTPUT>"
```

For a pre-staged failover credential that can only generate DR operation tokens, the narrower policy is `policies/dr-operation-token-generator.hcl` (see Step 8).

## Step 4 — Enable DR primary mode on cluster A

```bash
# Restricted endpoint: root token, or sudo on this exact path.
vault write -f sys/replication/dr/primary/enable

# Or send the JSON payload (optional primary_cluster_addr advertisement):
# vault write sys/replication/dr/primary/enable @../../config/dr-primary-enable.json
```

The guarded wrapper `config/enable-dr-primary.sh` does this check, enables the primary, and mints the activation token in one step.

## Step 5 — Mint a wrapped activation token on the primary

```bash
# id is an operator-chosen label; ttl is the lifetime of the single-use wrapping token.
umask 077
vault write -format=json sys/replication/dr/primary/secondary-token \
  id="us-east" \
  ttl="30m" > dr-secondary-activation.wrap.json
chmod 600 dr-secondary-activation.wrap.json
```

The response contains the wrapping token under `wrap_info.token`. It is single-use and expires after `ttl` (here 30 minutes). Do not paste it into chat or tickets; deliver the file out of band and delete it after Step 6.

Alternative without the secondary calling the primary API: run `vault write -f sys/replication/dr/secondary/generate-public-key` on the secondary, pass that public key as `secondary_public_key` to the `secondary-token` call, and deliver the wrapped token to the secondary.

## Step 6 — Enable DR secondary mode on cluster B (destructive)

Switch terminals to the secondary cluster:

```bash
# Terminal B: secondary cluster (cluster B)
export VAULT_ADDR="<SECONDARY_API_ADDR>"
export VAULT_CACERT="<CA_CERT_PATH>"
export VAULT_TOKEN="<SECONDARY_ROOT_TOKEN>"
export VAULT_NAMESPACE=""

# DESTRUCTIVE: wipes all data on this cluster. Confirm it is a dedicated standby first.
vault write sys/replication/dr/secondary/enable \
  token="<WRAPPING_TOKEN>" \
  primary_api_addr="<PRIMARY_API_ADDR>" \
  ca_file="<CA_CERT_PATH>"
```

`<WRAPPING_TOKEN>` is the `wrap_info.token` value from Step 5. The secondary calls the primary API to unwrap it, which is why `primary_api_addr` and `ca_file` matter. `config/enable-dr-secondary.sh` wraps this with a confirmation prompt that reads the token from the saved file without printing it. Then delete the file:

```bash
rm -f dr-secondary-activation.wrap.json
```

## Step 7 — Verify the replication link on both clusters

```bash
# On the primary
vault read sys/replication/dr/status | grep -E 'mode|state|known_secondaries|last_dr_wal'

# On the secondary
vault read sys/replication/dr/status | grep -E 'mode|state|connection_state|last_remote_wal|secondary_id'
```

Expected: primary reports `mode: primary` and `state: running` with the secondary listed under `known_secondaries`; the secondary reports `mode: secondary`, `state: stream-wals`, and `connection_state: ready` once replication catches up. The primary's `secondaries[].connection_status` should be `connected`.

Also confirm the secondary is doing its job as a standby — normal client requests are rejected until promotion:

```bash
# On the secondary: expects "path disabled in replication DR secondary mode"
vault read secret/example || true
```

(That error is expected; the request is rejected before any mount lookup happens. It does not mean replication is broken.)

## Step 8 — (Optional drill) Promote the DR secondary

Only perform this in a scheduled drill window or a real failover. Steps 8a to 8d run on the **secondary** cluster.

### 8a. Pre-stage a failover credential on the primary (Vault 2.0.0+)

Vault 2.0.0+ requires a valid Vault token that the secondary accepts on every DR operation token call. Create a batch token on the primary ahead of time with only the generation policy:

```bash
# On the PRIMARY (cluster A)
vault policy write dr-operation-token-generator ../../policies/dr-operation-token-generator.hcl
vault token create \
  -type=batch \
  -policy=dr-operation-token-generator \
  -ttl=720h \
  -display-name=dr-failover-batch
```

Store that token out of band with the failover runbook. Batch tokens cannot be renewed or revoked, so the TTL is your exposure window (here 30 days). On Vault versions before 2.0.0 these endpoints were unauthenticated; confirm your version's behavior.

### 8b. Start token generation on the secondary

```bash
# On the SECONDARY (cluster B)
export VAULT_TOKEN="<PRIMARY_FAILOVER_BATCH_TOKEN>"   # Vault 2.0.0+ requirement
vault operator generate-root -dr-token -init
```

Record the printed `Nonce` and `OTP`. Share the nonce with key holders; keep the OTP with the person who started the attempt.

### 8c. Collect a quorum of key shares

Each key holder (from a separate terminal) submits one share:

```bash
vault operator generate-root -dr-token -nonce="<NONCE>"
# Prompted for a key share: <RECOVERY_KEY_OR_UNSEAL_KEY>
```

When the threshold is reached, the command prints the encoded operation token.

### 8d. Decode and promote

```bash
vault operator generate-root -dr-token -decode="<ENCODED_OPERATION_TOKEN>" -otp="<OTP>"
# Store the decoded value in a shell variable without echoing it:
# DR_OPERATION_TOKEN="<DR_OPERATION_TOKEN>"
vault write sys/replication/dr/secondary/promote dr_operation_token="<DR_OPERATION_TOKEN>"
```

Optionally pass `primary_cluster_addr="<NEW_PRIMARY_CLUSTER_ADDR>"` to advertise the promoted cluster to future secondaries. Do not pass `force=true` unless you have confirmed the old primary is unrecoverable; `force` promotes even when Vault cannot verify the primary is down and can create split-brain.

### 8e. Verify the promoted cluster and clean up

```bash
vault read sys/replication/dr/status | grep -E 'mode|state'
vault status -format=json | jq '{initialized, sealed, version}'

# Delete the operation token now; it has no TTL.
vault write sys/replication/dr/secondary/operation-token/delete \
  dr_operation_token="<DR_OPERATION_TOKEN>"
unset DR_OPERATION_TOKEN
```

If the old primary is still healthy, never leave two primaries running. Demote it with `vault write -f sys/replication/dr/primary/demote`: it keeps its data and cluster ID, stops trying to act as primary, and does not contact another primary until you reconnect it with `update-primary` (which needs a DR operation token). Otherwise shut it down until it can be rebuilt. Do not run `sys/replication/dr/primary/disable` unless you accept that re-enabling gives the cluster a new ID and forces a wipe of any secondary that connects to it.

To practice the enable, status, and demote calls without licensed clusters you can use a local `vault server -dev` Enterprise server — it is an in-memory, local development only server with no persistence and no TLS, so never use it to simulate a real failover.

## Step 9 — Run the read-only verification script

```bash
# From this directory, with VAULT_ADDR / VAULT_TOKEN pointing at a cluster
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) only reads health, license status, replication status, and token capabilities. It never writes, never promotes, and never prints a token. Run it once with `VAULT_ADDR` set to the primary and once with it set to the secondary.

## Step 10 — Rotate, revoke, or tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md) to revoke activation tokens, delete DR operation tokens, disable replication on either side, and remove the example policies. Typical teardown after a drill:

```bash
# On the non-primary side only, after deciding which cluster keeps serving traffic
vault write sys/replication/dr/secondary/disable dr_operation_token="<DR_OPERATION_TOKEN>"
vault policy delete replication-operator
vault policy delete dr-operation-token-generator
```

## What just happened

- **Activation tokens are short-lived and single-use.** The wrapping token from Step 5 lives for `ttl=30m` in this walkthrough; if it expires or is used, mint a new one. The activation token it wraps grants full access to all replicated data, so it is treated like a root token.
- **DR secondaries hold no client traffic.** While in secondary mode they refuse requests, but they keep replicated tokens and leases, so after promotion clients can keep using existing tokens without re-authenticating.
- **Blast radius of promotion.** The secondary is only as current as its last applied WAL entry (`last_remote_wal` versus the primary's `last_dr_wal`). Any primary writes accepted after that point are lost on promotion; the data-loss window equals replication lag at the moment of failure.
- **Blast radius of disable.** Disabling the DR primary and re-enabling it later generates a new cluster ID, which invalidates existing secondaries; they must be re-enabled with new activation tokens.
- **DR is not a backup.** Deletes and corruption replicate to the secondary. Keep independent snapshots.

## Version notes to confirm before a real failover

- Vault 2.0.0+ requires a valid Vault token on DR operation token generation and deletion endpoints, and DR secondaries accept root tokens created on the primary. Older versions allowed unauthenticated calls on some of these endpoints.
- `vault operator generate-root -dr-token` flags and the `generate-operation-token` API path are current as of the official Vault Enterprise documentation for the 1.11+ and 2.x lines; check the flags on your binary with `vault operator generate-root -help`.
- Secondaries must run the same or a newer Vault version than the primary.
