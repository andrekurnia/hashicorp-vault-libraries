# Performance Replication — Vault Enterprise read-serving secondaries

**Vault Enterprise** — requires a valid Vault Enterprise license and Enterprise binaries on both clusters. Performance replication is a Vault Enterprise feature; it is not available in Vault Community Edition, and nothing in this repository touches a live cluster. Every command is a template derived from the official Vault Enterprise documentation.

- **Edition:** Vault Enterprise with Performance Replication in the license features. Confirm with `vault read sys/license/status` and look for `Performance Replication` under `data.features`.
- **Minimum Vault version:** 1.11+ recommended. Path filters, dynamic filters, and the `update_primary_addrs` parameter are present across the 1.11+ / 2.x documentation; confirm exact field names against your version before automating.
- **Binary requirement:** Performance secondaries must run the same Vault Enterprise version or newer than the primary. Never replicate from a newer primary to an older secondary.

## What it is

Performance replication connects one **performance primary** cluster to one or more **performance secondary** clusters. Secondaries receive configuration, policies, and shared secrets (KV values, `transit` keys, PKI configuration, auth methods, and so on) from the primary, then serve client requests locally:

- Reads of replicated data are answered on the secondary (eventually consistent, usually milliseconds behind).
- `transit` encrypt/decrypt/sign/verify, token creation, dynamic-secret leases, and PKI issuance happen on the secondary itself.
- Writes to replicated data (KV writes, policy/role/mount changes) are forwarded transparently to the primary.
- Tokens and leases are **local** to each cluster: a token issued on one cluster does not work on another.
- **Local mounts** (`vault secrets enable -local ...`) exist only on the cluster where they are created. They are not replicated to performance secondaries, but they do replicate to DR secondaries.
- **Path filters** restrict which mounts and namespaces replicate to a specific secondary, for example for data-residency requirements.

Performance replication is not a disaster recovery solution. Add a DR secondary to the performance primary and to each performance secondary that serves clients (see [DR replication](../dr-replication/README.md)).

## When to use it / When NOT to use it

**Use performance replication when you need:**

- Lower read latency by placing a secondary near clients in each region.
- Horizontal throughput for high-volume work such as `transit` encryption as a service.
- Data locality: keep selected mounts or namespaces out of a region using path filters and local mounts.
- Regional resilience for reads: a disconnected secondary keeps serving reads and local operations.
- Centralized configuration management with local serving (policies, mounts, and shared secrets authored on the primary).

**Do NOT use performance replication when:**

- You need a standby that takes over with the same tokens and leases after losing the primary — that is [DR replication](../dr-replication/README.md).
- You expect active-active writes. Only one performance primary may be active; two primaries can lose data when they reconnect.
- You expect tokens or leases to be shared across clusters; they are local and clients must authenticate per cluster.
- You need snapshots or local mount data replicated to other performance clusters; automated integrated storage snapshots and local mounts are not replicated.
- You are on Vault Community Edition or have only one failure domain.

## How it works

```
                      +----------------------------------+          +----------------------------------+
                      | Performance Primary              |          | Performance Secondary            |
   writes ----------->| api :8200   cluster :8201        |          | api :8200   cluster :8201        |
   (forwarded)        | - owns replicated state          |  async   | - serves reads locally           |
                      | - accepts forwarded writes       |=========>| - transit / tokens / leases local|
   clients ---------->| - issues tokens & leases locally |  mTLS    | - forwards writes to primary     |
                      | - lists known_secondaries        |          | - local mounts stay local        |
                      +----------------------------------+          +----------------------------------+
                                 ^                                          |
                                 |  path filter per secondary cluster ID    |  promote (manual,
                                 |  allow or deny selected mounts/paths     |  no dr op token)
                                 +------------------------------------------+-------------------> new primary
```

1. **Enable the primary.** `POST sys/replication/performance/primary/enable` (restricted endpoint: root token or `sudo` on the exact path) activates performance replication on a cluster where replication is currently disabled. If the cluster is a secondary already, it must be promoted or disabled first.
2. **Mint an activation token.** `POST sys/replication/performance/primary/secondary-token` with `id` and `ttl` (default `30m`) returns a response-wrapped token. The docs explicitly require `sudo` capability for this endpoint. As with DR, a secondary can supply `secondary_public_key` (from `sys/replication/performance/secondary/generate-public-key`) so activation does not call back to the primary API.
3. **Enable the secondary.** `POST sys/replication/performance/secondary/enable` with `token`, optional `primary_api_addr`, and optional `ca_file`/`ca_path`. **This immediately clears all data on the secondary.**
4. **Replicate over the cluster port.** Peers exchange data over `:8201` with mutual TLS. Status is available unauthenticated from `GET sys/replication/performance/status`: the primary reports `mode: primary`, `state: running`, `known_secondaries`, `last_performance_wal`, and per-secondary `connection_status`; the secondary reports `mode: secondary`, `state: stream-wals`, `connection_state: ready`, `known_primary_cluster_addrs`, and `last_remote_wal`.
5. **Filter with path filters.** `POST sys/replication/performance/primary/paths-filter/:id` where `:id` is the secondary's **cluster ID** (the `secondary_id` field from the secondary's status, not an arbitrary name). Parameters are `mode` (`allow` default, or `deny`) and `paths` (for example `["secret/", "ns1/"]`). Read with `GET`, remove with `DELETE` on the same path. `GET .../primary/dynamic-filter/:id` and `.../secondary/dynamic-filter/:id` show the dynamically computed filter. All of these endpoints are restricted and require `sudo`.
6. **Forward writes, serve reads.** When a client sends a request that changes replicated state, the secondary forwards it to the primary transparently. Read-heavy paths (KV reads, transit operations) complete locally. If disconnected, reads still succeed (possibly stale), transit and PKI issuance still work, local mounts work, and writes to replicated data fail until the connection returns.
7. **Promote manually, one primary only.** `POST sys/replication/performance/secondary/promote` promotes a secondary. Unlike DR promotion, it does not take a `dr_operation_token`; it is a restricted endpoint (root or `sudo`). Demote the original primary first (`sys/replication/performance/primary/demote`), because two primaries can lose data when they reconnect. **After promotion, clients must authenticate again** on the new primary because tokens are local.
8. **Re-point with update-primary.** `POST sys/replication/performance/secondary/update-primary` takes either `token` (plus optional `primary_api_addr`, `ca_file`, `ca_path`) or `update_primary_addrs` (a list of cluster addresses, for example `["10.0.0.2:8201"]`). The two options are mutually exclusive. The official guidance is to prefer `token` on DR secondaries and `update_primary_addrs` on performance secondaries. Changing the primary assignment does not wipe data, but re-creating a secondary token with `update-primary` means **its path filter must be re-created**.
9. **Revoke a secondary.** `POST sys/replication/performance/primary/revoke-secondary` with `id` stops accepting that secondary.

## Prerequisites

- **License:** Vault Enterprise on every cluster with `Performance Replication` in `vault read sys/license/status`.
- **Clusters:** one primary and at least one secondary, all initialized, unsealed, with separate storage and unique cluster IDs.
- **Network:** secondary to primary on the cluster port (`8201`) and, for wrapped-token activation, the primary API port (`8200`). The primary needs to reach each secondary's cluster port. Trust TLS certificates with `ca_file` or `ca_path` (or system roots).
- **Credentials:** root token or `sudo` token on the primary for `primary/*` endpoints; root token on a secondary to run `secondary/enable`. Use `policies/replication-operator.hcl` for operators.
- **Uniqueness:** performance secondaries that serve clients should each also have a DR secondary if you need failover. Plan mount paths so local mounts never collide with shared (replicated) mount paths.
- **Destructive warnings:** `secondary/enable` wipes all data on the target cluster. Demote the original primary before promoting another. When combining topologies, set up performance replication first and add DR secondaries to the performance primary and to each performance secondary afterwards.

## Step-by-step walkthrough

The ordered runbook is in [`examples/basic/README.md`](examples/basic/README.md). In outline:

1. Preflight both clusters: Enterprise license, unsealed, compatible versions, unique cluster IDs.
2. Enable the performance primary on cluster A (`config/enable-perf-primary.sh` or `vault write -f sys/replication/performance/primary/enable`).
3. Mint a wrapped activation token with `id` and an explicit `ttl="30m"`.
4. Enable the performance secondary on cluster B (`config/enable-perf-secondary.sh`).
5. Confirm `state: stream-wals`, `connection_state: ready`, and `connection_status: connected`.
6. Demonstrate the model: create a token on the secondary (it does not exist on the primary), read a replicated KV secret on the secondary, write a KV secret through the secondary (forwarded to the primary), and create a local mount on the secondary that does not appear on the primary.
7. Apply a path filter scoped to the secondary cluster ID (`config/paths-filter.json`).
8. (Drill) Demote the primary, promote the secondary, and confirm clients must re-authenticate on the new primary. Re-point any other secondaries with `update_primary_addrs`.

Supporting files:

- [`config/enable-perf-primary.sh`](config/enable-perf-primary.sh), [`config/enable-perf-secondary.sh`](config/enable-perf-secondary.sh) — guarded enable scripts that never print tokens.
- [`config/perf-primary-enable.json`](config/perf-primary-enable.json), [`config/perf-secondary-enable.json`](config/perf-secondary-enable.json), [`config/paths-filter.json`](config/paths-filter.json) — API payloads.
- [`config/vault-replication.hcl`](config/vault-replication.hcl) — server config snippet with `api_addr`, `cluster_addr`, and the `replication` tuning stanza.
- [`policies/replication-operator.hcl`](policies/replication-operator.hcl) — least-privilege operator policy with `sudo` only on the exact paths.
- [`policies/replication-readonly.hcl`](policies/replication-readonly.hcl) — read-only status policy for monitoring.

## Verification

Run [`verify.sh`](verify.sh) (strictly read-only). It checks:

- cluster health, version, and whether the license lists Performance Replication;
- `sys/replication/performance/status` fields: `mode`, `state`, `connection_state`/`connection_status`, `known_secondaries`, `known_primary_cluster_addrs`, `last_performance_wal`, `last_remote_wal`;
- combined status from `sys/replication/status`;
- capability probes for the operator token;
- never writes and never prints a token or key.

Run it against each cluster by changing `VAULT_ADDR`. For path filters it only points you to the read command, because the filter endpoints are restricted and need `sudo`.

## Rotation and revocation

See [`rotate-revoke.md`](rotate-revoke.md) for the full procedure. In short:

- Activation tokens are single-use with the TTL you choose (default `30m`); revoke an unused secondary with `sys/replication/performance/primary/revoke-secondary` and mint a fresh token.
- Re-pointing a secondary via `update-primary` with a new token requires re-creating its path filter.
- On promotion, demote the old primary first, and expect every client to authenticate again.
- Disable with `sys/replication/performance/primary/disable` or `sys/replication/performance/secondary/disable`; re-enabling changes the cluster ID, so other clusters must be re-initialized or re-pointed.

## Troubleshooting

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| Writes to KV or mounts through a secondary fail with a forwarding error | Secondary is disconnected from the primary and cannot forward writes to replicated data | Restore connectivity on port 8201 and check `connection_state` on the secondary and `connection_status` on the primary |
| Client token works on the secondary but returns `permission denied` on the primary | Tokens are local to the cluster that issued them; performance replication does not replicate tokens | Authenticate separately against each cluster; do not reuse tokens across clusters |
| New KV write on the primary is not visible on the secondary immediately | Replication is asynchronous; reads on secondaries are eventually consistent | Retry the read; check `last_remote_wal` against the primary's `last_performance_wal` |
| Path filter call returns `permission denied` | Path filter endpoints are restricted and require `sudo`, and the `:id` must be the secondary cluster ID | Use the operator policy with `sudo` on `sys/replication/performance/primary/paths-filter/*` and read `secondary_id` from the secondary's status |
| Path filter applied but a mount still replicates | Path filter was recreated under a new secondary token without re-applying the filter, or the path does not match | Re-apply `paths-filter/:id` after `update-primary`; use exact mount paths such as `secret/` or `ns1/` |
| Secondary status shows `state: stream-wals` but `connection_state: disconnected` | Network interruption, certificate trust problem, or the primary was disabled | Check cluster port reachability and CA trust on both sides; check the primary's `known_secondaries` |
| Local mount data appears on a performance secondary | The mount was created without `-local`, so it is a shared mount and replicates | Create local-only mounts with `vault secrets enable -local ...`; avoid paths that collide with shared mounts |
| After promotion clients get `permission denied` on the new primary | Client tokens were issued by the old primary and are local to it; performance promotion does not carry tokens | Re-authenticate clients on the new primary; migrate or reissue dynamic credentials |
| Two primaries reconciled and data was lost | More than one performance primary was active at once | Always demote the original primary before promoting a secondary; restore from snapshot if needed |
| `update-primary` with `token` and `update_primary_addrs` fails | The two parameters are mutually exclusive | Send exactly one of them; prefer `update_primary_addrs` for performance secondaries |

## Security notes

- **Activation tokens grant access to all replicated data.** The wrapping token is single-use, expires after the chosen TTL (default `30m`), and should be delivered out of band.
- **Tokens are cluster-local.** Do not assume a token created on the primary can be used on a secondary. Scope policies and auth per cluster and plan re-authentication for promotion.
- **`sudo` is powerful.** Every `sys/replication/*` endpoint is restricted. Grant `sudo` only on exact paths and only to break-glass replication operators; monitoring gets `policies/replication-readonly.hcl`.
- **Path filters and local mounts are data-residency controls, not access controls.** They decide what data lands where. Keep local mount paths disjoint from shared mounts; a shared mount that collides with a local mount path stops replication on the secondary.
- **Snapshots are per cluster.** Automated integrated storage snapshots are not replicated; configure backups on the primary and every secondary.
- **Audit devices and policies replicate.** Changes to audit configuration and ACL policies on the primary reach performance secondaries, so protect who can modify them on the primary (and remember writes through a secondary are forwarded).
- **Performance replication is not DR.** Add DR secondaries to each performance cluster that serves clients.

## Related

- [DR replication](../dr-replication/README.md) — standby replication that preserves tokens and leases for failover.
- [Seal-wrap and HSM](../seal-wrap/README.md) — key protection and recovery-key ceremonies for every cluster.
- [Namespaces](../namespaces/README.md) — namespaces replicate like other configuration unless filtered.
- [Sentinel](../sentinel/README.md) — guardrails evaluated on each cluster that serves requests.
- [Performance replication example](examples/basic/README.md)
- [Verification script](verify.sh)
- [Rotation and revocation](rotate-revoke.md)
- [Vault core basics](../../../vault-core/README.md)
