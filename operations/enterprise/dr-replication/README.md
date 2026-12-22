# DR Replication — Vault Enterprise disaster recovery replication

**Vault Enterprise** — requires a valid Vault Enterprise license and Enterprise binaries on both clusters. Disaster recovery (DR) replication is a Vault Enterprise feature; it is not available in Vault Community Edition, and nothing in this repository touches a live cluster. Every command here is a template built from the official Vault Enterprise documentation.

- **Edition:** Vault Enterprise with a license whose feature list includes DR Replication. Check with `vault read sys/license/status` and look for `DR Replication` in `data.features`.
- **Minimum Vault version:** 1.11+ recommended. The DR operation token flow (`generate-operation-token/*`) requires a recent 1.11+ release, and Vault 2.0.0+ additionally requires a valid Vault token when generating a DR operation token (confirm the exact behavior for your version before a real incident).
- **Binary requirement:** Both clusters must run the same or a compatible Vault Enterprise version. A newer primary cannot replicate to an older secondary; secondaries must run the same version or newer.

## What it is

DR replication asynchronously streams the entire state of a Vault Enterprise **primary** cluster to one or more **DR secondary** clusters. A DR secondary holds the replicated data (secrets, policies, auth methods, configuration, tokens, and leases) in a near-ready state, but it rejects normal client requests while it is a secondary. An operator promotes it to primary during a disaster or a DR drill, and it begins serving traffic.

Key properties:

- DR is a standby replicated copy in another failure domain, not a read replica and not a backup.
- Tokens and leases replicate to the DR secondary, so after promotion clients generally continue with the same tokens without re-authenticating (unlike performance replication).
- Promotion is manual. Vault never promotes a DR secondary on its own.
- Deletions and corruption replicate too, so DR does not replace snapshots for point-in-time recovery.
- One primary per replication set. Only one cluster may act as primary at a time.

## When to use it / When NOT to use it

**Use DR replication when you need:**

- A warm standby in a second region or zone that can take over after a site loss.
- Recovery that preserves tokens, leases, policies, mounts, and audit configuration without a rebuild.
- A documented promotion runbook and regular DR drills for compliance.
- Protection against losing the primary cluster or its storage while RPO is measured in seconds of replication lag.

**Do NOT use DR replication when:**

- You need secondaries to serve client reads to scale horizontally — use [performance replication](../performance-replication/README.md) instead.
- You need automatic failover with no human decision — Vault has no built-in auto-promotion; use an external orchestrator that calls the promote endpoint.
- You need point-in-time recovery from accidental deletion or ransomware — use Vault snapshots/backups; DR faithfully replicates destructive changes.
- You are on Vault Community Edition or only have a single cluster with no second failure domain.
- You want to test commands against a throwaway cluster — use `vault server -dev` for local experiments only and never treat that as a DR topology.

## How it works

```
                      +--------------------------------+          +--------------------------------+
                      | Primary (active)               |          | DR Secondary (standby)         |
   clients ---8200--->| api :8200   cluster :8201      |          | api :8200   cluster :8201      |
                      | - serves reads and writes      |          | - rejects client requests      |
                      | - writes WAL entries           |          | - replays WAL into storage     |
                      | - tracks known_secondaries     | mTLS     | - holds the same tokens/leases |
                      |                                |=========>| - reports state stream-wals    |
                      +--------------------------------+  async   +--------------------------------+
                                 |                                       |
                                 |  activation (wrapped JWT or           |  promotion requires
                                 |  secondary public key)                |  a DR operation token
                                 v                                       v
                      sys/replication/dr/primary/...          sys/replication/dr/secondary/...
```

1. **Enable the primary.** `POST sys/replication/dr/primary/enable` turns the active cluster into a DR primary. This is a restricted endpoint: it requires a root token or a token with `sudo` on that exact path.
2. **Generate a secondary activation token.** `POST sys/replication/dr/primary/secondary-token` with an `id` (for example `us-east`) and a `ttl` (default `30m`) returns a response-wrapped activation token. The wrapping token is single-use and expires after the TTL. Alternatively, the secondary can generate a public key (`sys/replication/dr/secondary/generate-public-key`) and the primary can wrap the activation token to that key with `secondary_public_key`, avoiding the secondary-to-primary API call.
3. **Enable the secondary.** `POST sys/replication/dr/secondary/enable` on the standby cluster with the unwrapped `token`, an optional `primary_api_addr`, and optional `ca_file`/`ca_path` for trusting the primary's TLS certificate. This endpoint immediately wipes any existing data on the secondary. The secondary unwraps the token by calling the primary's API address (`:8200`) unless the public-key method is used.
4. **Replication runs over the cluster port.** Primary and secondary exchange data over the cluster address (`:8201` by default) using mutually authenticated TLS. Status reports `state: "stream-wals"` and a numeric `last_remote_wal` on the secondary, and `state: "running"`, `known_secondaries`, and per-secondary `connection_status` on the primary.
5. **Promotion is a runbook decision.** To promote a DR secondary, an operator first generates a **DR operation token** on the secondary using a quorum of the primary's unseal keys (Shamir) or recovery keys (auto-unseal). Either call the `generate-operation-token` endpoints directly (`attempt` starts and returns a nonce plus a one-time password, `update` accepts key shares, and the encoded result is decoded with the OTP) or run the same flow with `vault operator generate-root -dr-token -init`, then `-dr-token -nonce="<NONCE>"` for each share, then `-dr-token -decode="<ENCODED_TOKEN>" -otp="<OTP>"`. Vault 2.0.0+ also requires a valid Vault token that the secondary accepts on every one of these calls (a root token or a long-lived batch token created on the primary, or an existing DR operation token); on Vault 2.0.0+ the secondary accepts root tokens created on the primary. The DR operation token has no TTL and stays valid until deleted.
6. **Promote.** `POST sys/replication/dr/secondary/promote` with `dr_operation_token`. A root token alone does not authorize promotion. Promotion data-loss window: the secondary is only as current as the last WAL it received (`last_remote_wal` versus the primary's `last_dr_wal`), so any writes accepted by the primary after that point are lost unless the primary is still reachable and can be reconciled via `update-primary`. Use `force=true` only after confirming the old primary is unrecoverable; it promotes even when Vault cannot verify the primary is down, which can create split-brain.
7. **Repoint or recover.** If you keep the old primary as a secondary, or point a secondary at a new primary, call `POST sys/replication/dr/secondary/update-primary` with the `dr_operation_token` and either a new activation `token` (plus optional `primary_api_addr`, `ca_file`, `ca_path`) or `update_primary_addrs`. Passing a blank `token` keeps the secondary role but forgets the previous primary.
8. **Revoke an activation token.** `POST sys/replication/dr/primary/revoke-secondary` with `id` stops the primary from accepting that secondary.

DR status can be read without authentication from `GET sys/replication/dr/status`; `GET sys/replication/status` combines DR and performance status in one response.

## Prerequisites

- **License:** Vault Enterprise on both clusters, with DR Replication in the license features (`vault read sys/license/status`).
- **Two clusters:** two independently initialized, unsealed Vault Enterprise clusters with separate storage backends and different cluster IDs. Never point a secondary at its own primary address or clone storage between them.
- **Network:** secondary can reach the primary cluster address on the cluster port (`8201` by default) and, for wrapped-token activation, the primary API port (`8200`). The primary reaches the secondary cluster port. TLS certificates must be trusted on both sides (`ca_file` / `ca_path`, or system roots).
- **Credentials:** root token or a `sudo`-capable token on the primary for `primary/*` endpoints, and root or `sudo` on the secondary for `secondary/enable` and `generate-public-key`. Promotion, disable, reindex, and update-primary additionally require the DR operation token.
- **Key material:** at least a threshold of recovery keys (auto-unseal/HSM) or unseal keys (Shamir) in the hands of separate key holders to generate a DR operation token. See [seal-wrap](../seal-wrap/README.md) for recovery-key and ceremony handling.
- **Destructive warnings:** enabling a secondary wipes all data on that cluster. Promoting can lose the last few writes of the old primary. Demoting and re-enabling a primary can change cluster IDs and invalidate secondaries.
- **Version policy:** upgrade secondaries before the primary. Never replicate from a newer Vault version to an older one.

## Step-by-step walkthrough

The complete runbook lives in [`examples/basic/README.md`](examples/basic/README.md). It assumes two Vault Enterprise clusters named `primary` and `secondary` and shows every command in order:

1. Confirm both clusters are Enterprise, healthy, unsealed, and on compatible versions.
2. Enable the DR primary on cluster A with `vault write -f sys/replication/dr/primary/enable` (or the JSON payload in `config/dr-primary-enable.json`).
3. Request an activation token with `vault write sys/replication/dr/primary/secondary-token id="us-east" ttl="30m"`. Capture the wrapping token and deliver it out of band.
4. Enable the DR secondary on cluster B with `vault write sys/replication/dr/secondary/enable token="<WRAPPING_TOKEN>" primary_api_addr="<PRIMARY_API_ADDR>" ca_file="<CA_CERT_PATH>"`.
5. Watch `vault read sys/replication/dr/status` on both clusters until the secondary reports `state: "stream-wals"` and the primary reports `connection_status: "connected"`.
6. Prove the secondary rejects client traffic (expected `path disabled in replication DR secondary mode` error), then, in a drill window, generate a DR operation token, promote, and verify the promoted cluster serves reads and writes.
7. Optionally re-point or disable the old primary and clean up operation tokens.

Supporting files:

- [`config/enable-dr-primary.sh`](config/enable-dr-primary.sh) — guarded primary enable plus activation-token request.
- [`config/enable-dr-secondary.sh`](config/enable-dr-secondary.sh) — guarded secondary enable with CA and API address placeholders.
- [`config/dr-primary-enable.json`](config/dr-primary-enable.json) and [`config/dr-secondary-enable.json`](config/dr-secondary-enable.json) — raw API payloads.
- [`config/vault-replication.hcl`](config/vault-replication.hcl) — the `api_addr`, `cluster_addr`, listener, and `replication` stanzas both clusters need.
- [`policies/replication-operator.hcl`](policies/replication-operator.hcl) — least-privilege operator policy covering the DR endpoints, with `sudo` only where the API requires it.
- [`policies/replication-readonly.hcl`](policies/replication-readonly.hcl) — read-only status policy for monitoring.

## Verification

Run [`verify.sh`](verify.sh) from this folder (or any directory, using its path). It is strictly read-only:

- reads `sys/health` and `sys/license/status` and checks that the DR Replication feature is licensed;
- reads `sys/replication/dr/status` (unauthenticated) and reports `mode`, `state`, `connection_state` or `connection_status`, `known_secondaries`, `last_dr_wal`, and `last_remote_wal`;
- checks operator capabilities with `vault token capabilities` against the replication paths;
- never calls a write endpoint and never prints a token, wrapping token, or recovery key.

For a two-cluster setup, run it with `VAULT_ADDR` pointed at each cluster in turn.

## Rotation and revocation

See [`rotate-revoke.md`](rotate-revoke.md) for the full procedure. In short:

- **Activation tokens** expire on their own after the `ttl` you chose (default `30m`) and are single-use. To invalidate an unused one, revoke the wrapping token or the associated secondary with `vault write sys/replication/dr/primary/revoke-secondary id="<SECONDARY_ID>"`.
- **DR operation tokens** have no TTL. Delete them immediately after use with `vault write sys/replication/dr/secondary/operation-token/delete dr_operation_token="<DR_OPERATION_TOKEN>"`.
- **Demote or disable replication** with `sys/replication/dr/primary/demote`, `sys/replication/dr/primary/disable`, or `sys/replication/dr/secondary/disable`. Disabling the primary and re-enabling it changes the cluster ID and forces secondaries to be re-initialized.
- **Rotate bootstrap credentials** (root tokens, unseal/recovery keys) on both clusters as part of the same change window so a recovered primary does not rely on stale credentials.

## Troubleshooting

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| Secondary returns `path disabled in replication DR secondary mode` to clients | Normal DR secondary behavior: it rejects client requests until promoted | Send traffic to the primary, or promote the secondary if this is a real failover/drill |
| `permission denied` calling `sys/replication/dr/primary/secondary-token` | Token lacks `sudo` capability on that exact path (all `sys/replication/*` endpoints are restricted) | Use the root token or a token bound to `policies/replication-operator.hcl`; `sudo` must be on the exact path, not only on a parent wildcard |
| Secondary enable fails to unwrap the token (`connection refused`, TLS error) | Secondary cannot reach `primary_api_addr` on port 8200, or does not trust the primary CA | Set `primary_api_addr` explicitly and pass `ca_file`/`ca_path`; or use the public-key activation flow so the secondary never calls the primary API |
| Activation token error: wrapping token not found, expired, or already used | Wrapping tokens are single-use with the TTL given at creation (default `30m`) | Generate a new token on the primary and enable the secondary immediately; never retry a consumed wrapping token |
| Replication stops after a Vault upgrade | Primary was upgraded before the secondary, or the secondary binary is older than the primary | Upgrade all secondaries first, then the primary; Vault refuses to replicate from a newer primary to an older secondary |
| `vault write sys/replication/dr/secondary/promote` fails asking for authorization | Promotion requires a DR operation token; a root token alone does not authorize it | Generate the DR operation token with a quorum of recovery/unseal keys and pass `dr_operation_token` |
| `update-primary` returns an error about unauthorized or unknown primary | The call requires the DR operation token, and `token` and `update_primary_addrs` are mutually exclusive | Provide `dr_operation_token` plus exactly one of `token` (with optional `primary_api_addr`, `ca_file`, `ca_path`) or `update_primary_addrs` |
| Secondary keeps trying to reconnect to a dead primary | The secondary still remembers the previous primary addresses | Run `update-primary` with `dr_operation_token` and `update_primary_addrs` listing the new primary cluster addresses, or `token=""` to forget the old primary |
| Primary shows `known_secondaries` empty or `connection_status: "disconnected"` | Secondary disabled, token revoked, cluster port blocked, or WAL streaming interrupted | Check firewall on port 8201 in both directions, confirm the secondary is unsealed, and re-enable or re-token the secondary |
| `force=true` promotion led to conflicting primaries | Both clusters believe they are primary (split-brain) | Stop traffic to the stale primary, demote or disable it, then rebuild it as a secondary with a fresh activation token |

## Security notes

- **The activation token is as sensitive as a root token.** Whoever holds it can enable a secondary that receives all replicated data. Deliver it out of band, keep the wrapping TTL short (default `30m`), and revoke unused secondaries promptly.
- **Restricted endpoints need `sudo` on the exact path.** Granting `sudo` on `sys/replication/*` broadly lets a token enable, disable, or re-tokenize replication. The example operator policy lists exact paths with explanatory comments.
- **The DR operation token bypasses root protection** for the secondary operations it authorizes. It has no TTL, so delete it right after the drill or failover finishes.
- **DR is not a backup.** Deleted secrets and corrupted data replicate to secondaries. Keep independent `vault operator raft snapshot save` backups and test restores.
- **Beware split-brain.** Before any promote or force-promote, confirm the old primary is unreachable or already demoted. Use fencing at the network or storage layer if possible.
- **Keep the cluster port private.** Port 8201 uses mTLS and should only be reachable from Vault peers, never from the public internet or general application networks.
- **Audit replication events.** Tune audit devices on both clusters so enable, promote, demote, and token-generation calls are logged; replicate audit device configuration is part of the replicated state on DR secondaries.

## Related

- [Performance replication](../performance-replication/README.md) — secondaries that serve reads and forward writes.
- [Seal-wrap and HSM](../seal-wrap/README.md) — recovery keys, rekey ceremonies, and auto-unseal, which underpin DR operation tokens.
- [Namespaces](../namespaces/README.md) — what gets replicated (every namespace is part of the replicated state).
- [Sentinel](../sentinel/README.md) — policy guardrails that apply on the active cluster and follow replicated configuration.
- [DR replication example](examples/basic/README.md)
- [Verification script](verify.sh)
- [Rotation and revocation](rotate-revoke.md)
- [Vault core basics](../../../vault-core/README.md)
