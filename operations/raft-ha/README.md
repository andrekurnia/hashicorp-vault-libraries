# Raft HA — run a highly available Vault OSS cluster on integrated storage

**Edition:** Vault OSS (Community Edition) · **Minimum Vault version:** 1.15+ for every CLI
subcommand used here (`vault operator raft list-peers|autopilot|snapshot inspect`,
`vault operator members`). Integrated storage HA itself has been generally available since
Vault 1.4; on an older build check `vault operator raft -help` before following the commands.

## What it is

Integrated storage ("Raft") is Vault's built-in, highly available storage backend. Every node in
the cluster keeps its own copy of a Raft log and a replicated state machine holding all of Vault's
data. One node is the **leader** and runs Vault as the **active** node; the others are hot
**standby** nodes that hold a full copy of the data and can take over within seconds.

A cluster of `N` voting nodes needs a quorum of `N/2 + 1` nodes to make progress: three nodes
tolerate one failure, five nodes tolerate two. Raft data on disk is already encrypted by Vault's
barrier — the files are ciphertext, and without the unseal keys (or the KMS key for
[auto-unseal](../auto-unseal/README.md)) they cannot be read.

## When to use it / When NOT to use it

**Use it when**

- You run self-managed Vault OSS in production and need HA without operating a separate Consul
  cluster.
- You want a storage backend that Vault owns end to end: one configuration file, one data
  directory, snapshots taken through the Vault API.
- You are replacing a single-node file backend and need a rolling, zero-downtime migration path.
- You need a documented failover story: leader election, `vault operator step-down`, autopilot
  health tracking.

**When NOT to use it**

- Local learning and single-process examples: use `vault server -dev` (in-memory, local
  development only) as shown in [`vault-core`](../../vault-core/README.md).
- Backup, restore and DR drills: those procedures are in
  [`operations/snapshot-restore/`](../snapshot-restore/README.md).
- Removing manual unseal: see [`operations/auto-unseal/`](../auto-unseal/README.md).
- Multi-region active/active or cross-region disaster recovery: that is a **Vault Enterprise**
  capability, covered by the [disaster-recovery failover topic](../enterprise/dr-replication/README.md).
- You already operate Consul for service discovery and want Vault to use it as its storage
  backend — that is a valid design; this folder does not cover it.

## How it works

```
                    clients / apps / operators / load balancer
                       │  HTTPS :8200  (api_addr of each node)
     ┌─────────────────┼──────────────────┐
     ▼                 ▼                  ▼
┌─────────────┐  ┌─────────────┐   ┌─────────────┐
│  vault-1    │  │  vault-2    │   │  vault-3    │
│  ACTIVE     │◄─┤  standby    ├──►│  standby    │  cluster port :8201
│  (leader)   │  │             │   │             │  mTLS, Raft RPCs
└──────┬──────┘  └──────┬──────┘   └──────┬──────┘
       │                │                 │
  /vault/data      /vault/data       /vault/data     Raft log + state (ciphertext)
       └──────────── quorum = 2 of 3 ─────────┘
```

- **Active vs standby.** Only the active node serves writes. Standby nodes forward client
  requests to the active node (that is why every node needs a correct `api_addr`) and return
  `429` on `sys/health`. If the active node dies, one standby wins the Raft election and becomes
  active automatically.
- **Quorum.** A write is acknowledged only after a majority of voters have stored it. Losing
  quorum (for example two of three nodes) stops all writes and reads of the barrier until a
  majority is reachable again.
- **Two listeners, one port pair.** Every node listens on `:8200` for the API/UI and `:8201` for
  Raft traffic. `:8201` is protected with mTLS using the node's listener certificate; firewall it
  so only cluster peers can reach it.
- **Join before unseal.** A new node starts sealed, contacts a leader through
  `/v1/sys/storage/raft/join` (either the `vault operator raft join` command or a `retry_join`
  stanza in its configuration), is added to the Raft configuration, and then must be unsealed
  with the **same seal** as the rest of the cluster — the same Shamir shares, or the same cloud
  KMS key when [auto-unseal](../auto-unseal/README.md) is used.
- **Initialization happens once.** Only the first node runs `vault operator init`. The others
  join an existing cluster and never initialize their own storage.
- **Autopilot.** Enabled by default on Vault 1.7+ clusters. It adds joining nodes as non-voters,
  promotes them to voters after `server_stabilization_time`, and (when `cleanup_dead_servers` is
  enabled) can remove dead servers. Dead-server cleanup is **off by default**.
- **`sys/health` status codes:** `200` active, `429` standby (unsealed), `474` standby cannot
  reach the active node, `501` uninitialized, `503` sealed. With `?standbyok=true` a healthy
  standby answers `200`, which is what most load-balancer health checks want.

## Prerequisites

- **Edition:** Vault OSS. Everything in this folder works without an Enterprise license.
- **Version:** Vault 1.15+ on every node, and the same version on every node.
- **Nodes:** 3 (lab or small production) or 5 (higher failure tolerance), each with its own data
  directory on persistent local disk, its own hostname and its own server certificate. Spread
  nodes across racks or availability zones and never put two voters behind the same power or
  network failure domain. Use NTP on every node.
- **TLS:** a certificate for each node whose SANs include the hostname/IP used in `api_addr`,
  `cluster_addr`, `retry_join` and by clients. One internal CA simplifies
  `retry_join` verification.
- **Network:** TCP 8200 reachable from clients (usually through a load balancer), TCP 8200 and
  8201 reachable between nodes, 8201 reachable from nowhere else.
- **Seal material:** 5 Shamir shares with a threshold of 3 held by different people, or a cloud
  KMS key when using auto-unseal.
- **Not a dev-server topic.** `vault server -dev` is in-memory storage and cannot form a Raft
  cluster. The runnable walkthrough in [`examples/basic/README.md`](examples/basic/README.md)
  starts three local Vault processes on loopback with TLS disabled — a local lab only. The
  production reference is [`config/vault.hcl`](config/vault.hcl) plus the systemd unit
  [`config/vault.service`](config/vault.service).

## Step-by-step walkthrough

This is the production procedure. For the copy-paste local three-node lab (loopback, TLS
disabled, local development only) follow [`examples/basic/README.md`](examples/basic/README.md).

1. **Install Vault on every node** (same package/binary version) and install the systemd unit:

   ```bash
   sudo install -m 0644 config/vault.service /etc/systemd/system/vault.service
   sudo systemctl daemon-reload
   sudo systemctl enable vault
   ```

2. **Write the configuration on every node.** Copy [`config/vault.hcl`](config/vault.hcl) to
   `/etc/vault.d/vault.hcl` and replace `<NODE_ID>` (`vault-1`, `vault-2`, …) and the peer
   hostnames. Put the node certificate, key and CA in `/etc/vault/tls/`.

3. **Start only the first node and initialize the cluster there:**

   ```bash
   sudo systemctl start vault
   export VAULT_ADDR="https://<NODE_1_HOSTNAME>:8200"
   vault status                                 # Initialized: false, Sealed: true

   # 5 shares, threshold 3: any 3 custodians can unseal or rekey.
   vault operator init -key-shares=5 -key-threshold=3
   ```

   With auto-unseal configured, initialize with recovery keys instead:
   `vault operator init -recovery-shares=5 -recovery-threshold=3` (see
   [`operations/auto-unseal/`](../auto-unseal/README.md)).

4. **Unseal node 1.** Three different key holders each run one command against node 1:

   ```bash
   vault operator unseal "<UNSEAL_KEY>"          # repeat with 3 distinct shares
   vault status                                 # Sealed: false, HA Mode: active
   ```

5. **Start nodes 2 and 3, then unseal each of them.** They find the leader through the
   `retry_join` stanzas in their configuration, join as sealed peers, and wait for unseal:

   ```bash
   sudo systemctl start vault                   # on vault-2 and vault-3

   export VAULT_ADDR="https://<NODE_2_HOSTNAME>:8200"
   vault operator unseal "<UNSEAL_KEY>"         # 3 distinct shares, same keys as node 1

   export VAULT_ADDR="https://<NODE_3_HOSTNAME>:8200"
   vault operator unseal "<UNSEAL_KEY>"         # 3 distinct shares
   ```

   Without `retry_join`, join explicitly from the new node before unsealing it:
   `vault operator raft join https://<LEADER_HOSTNAME>:8200` (add
   `-leader-ca-cert=@/etc/vault/tls/ca.crt` when the leader's CA is not in the system trust
   store).

6. **Check membership and cluster health** from any unsealed node:

   ```bash
   export VAULT_ADDR="https://<NODE_1_HOSTNAME>:8200"
   vault operator raft list-peers               # 3 peers, all voter=true
   vault operator members                       # active node plus peers it heard from
   vault read sys/health                        # 200 active, 429 standby
   ```

7. **Tune autopilot.** `vault operator raft autopilot set-config` resets any flag you omit to
   its default, so pass every value explicitly. For a three-voter cluster:

   ```bash
   vault operator raft autopilot set-config \
     -cleanup-dead-servers=true \
     -min-quorum=3 \
     -server-stabilization-time=10s \
     -last-contact-threshold=10s \
     -dead-server-last-contact-threshold=24h \
     -max-trailing-logs=1000

   vault operator raft autopilot get-config
   vault operator raft autopilot state
   ```

   `-min-quorum=3` means autopilot will not remove a dead server if that would leave fewer than
   three voters. Raise `dead_server_last_contact_threshold` (default `24h`) only for short
   maintenance windows — it must exceed the longest expected node outage, otherwise a healthy
   node that is merely rebooting can be treated as dead.

8. **Create least-privilege operator access and revoke the bootstrap root token.** Write the two
   reference policies in [`policies/`](policies/) and issue a short-lived operator token:

   ```bash
   vault policy write raft-operator policies/raft-operator.hcl
   vault policy write health-reader policies/health-reader.hcl

   vault token create \
     -policy=raft-operator -policy=health-reader \
     -ttl=30m -max-ttl=2h \
     -display-name=raft-ops \
     -field=token > /tmp/raft-ops-token

   # The bootstrap root token is no longer needed once policies exist.
   vault token revoke "<ROOT_TOKEN>"
   ```

   [`policies/raft-operator.hcl`](policies/raft-operator.hcl) grants read of the Raft
   configuration, autopilot read/update, peer removal and `sys/step-down` (which Vault requires
   `sudo` on). [`policies/health-reader.hcl`](policies/health-reader.hcl) grants read-only
   `sys/health` and `sys/seal-status` for monitoring.

9. **Rehearse a planned failover** during a maintenance window with the operator token:

   ```bash
   export VAULT_TOKEN="$(cat /tmp/raft-ops-token)"
   vault operator step-down                     # active node hands leadership to a standby
   for host in vault-1 vault-2 vault-3; do
     printf '%s -> HTTP %s\n' "$host" \
       "$(curl -s -o /dev/null -w '%{http_code}' "https://$host:8200/v1/sys/health")"
   done
   ```

   Exactly one node should answer `200` (active) and the others `429` (standby).

## Verification

Run the read-only checks in [`verify.sh`](verify.sh) with the operator token exported:

```bash
export VAULT_ADDR="https://<NODE_1_HOSTNAME>:8200"
export VAULT_TOKEN="$(cat /tmp/raft-ops-token)"
bash verify.sh
```

Expected output shape:

| Check | Command | Expected |
|---|---|---|
| Seal and HA mode | `vault status -format=json` | `"initialized": true`, `"sealed": false` |
| Health code | `curl -s -o /dev/null -w '%{http_code}' "$VAULT_ADDR/v1/sys/health"` | `200` on the active node, `429` on standbys |
| Membership | `vault operator raft list-peers` | 3 (or 5) peers, all `voter=true`, distinct addresses |
| Autopilot | `vault operator raft autopilot get-config` | `cleanup_dead_servers true`, `min_quorum 3`, `dead_server_last_contact_threshold 24h` |
| Autopilot health | `vault operator raft autopilot state` | `Healthy: true`, `Failure Tolerance: 1` on a 3-node cluster |
| Operator capabilities | `vault token capabilities sys/storage/raft/autopilot/configuration` | `[read update]` |
| Monitoring capabilities | `vault token capabilities sys/health` | `[read]` |

`verify.sh` only reads state — it never prints secrets, unseal shares, tokens or snapshot data.
It exits non-zero when the cluster is sealed or the operator policy is missing.

## Rotation and revocation

Full commands are in [`rotate-revoke.md`](rotate-revoke.md). Summary:

- **Node certificates:** replace the certificate files on one node at a time and send `SIGHUP`
  (`sudo systemctl reload vault`); Vault reloads listener TLS certificates without a restart.
  Confirm the new expiry with `vault status` (it reports each node's certificate dates) before
  moving to the next node.
- **Unseal keys and the storage encryption key:** follow
  [`operations/rekey/rotate-revoke.md`](../rekey/rotate-revoke.md). `vault operator rekey` changes
  the Shamir shares; `vault operator rotate` rotates the storage encryption key (not the unseal
  keys and not the root token).
- **Root and operator tokens:** rotate the root token with `vault operator generate-root`, then
  revoke the old one. Operator tokens are short-lived; revoke by accessor
  (`vault token revoke -accessor "<ACCESSOR>"`) or by value.
- **A node:** `vault operator raft remove-peer <SERVER_ID>`, stop Vault on that node, and delete
  its data directory and seal material before the hardware is reused. A removed node keeps stale
  Raft state and must not be started again without wiping its data directory.
- **Policies:** `vault policy delete raft-operator` and `vault policy delete health-reader` when
  the operator workflow is retired.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `vault status` shows `Sealed: true` after a node restart | Shamir-sealed nodes never auto-unseal; systemd restarted the process. | Unseal that node with 3 distinct shares; it rejoins the cluster automatically. Consider [auto-unseal](../auto-unseal/README.md). |
| A new node never appears in `vault operator raft list-peers` | `retry_join` missing or pointing at a sealed/standby address; wrong CA; certificate SAN mismatch. | Inspect `journalctl -u vault` on the new node; confirm the leader is unsealed; then run `vault operator raft join https://<LEADER_HOSTNAME>:8200` on the new node and unseal it. |
| `x509: certificate signed by unknown authority` or hostname errors on join | The joining node does not trust the leader's CA, or `leader_api_addr` does not match a certificate SAN. | Set `leader_ca_cert_file` in `retry_join` (or pass `-leader-ca-cert=@/etc/vault/tls/ca.crt` to `raft join`); issue certificates whose SANs match the hostnames used. |
| `vault read sys/health` returns `429` | The node is an unsealed standby — normal for every node except the active one. | Nothing to fix; point the load balancer at all nodes and accept `200` and `429`, or use `?standbyok=true`. |
| `vault read sys/health` returns `474` | Standby cannot reach the active node. | Check that TCP 8201 (and 8200) is open between nodes and that the active node is running. |
| Writes fail with a quorum or `no leader` error | Fewer than `N/2 + 1` voters are reachable. | Bring the failed nodes back; never delete data directories to "fix" quorum. If they are unrecoverable, rebuild the cluster and restore a snapshot (see [`operations/snapshot-restore/`](../snapshot-restore/README.md)). |
| Autopilot did not remove a dead server | `cleanup_dead_servers` defaults to `false`, or `min_quorum` prevents removal. | Run `vault operator raft autopilot set-config` with every flag explicit, or remove the peer manually with `vault operator raft remove-peer <SERVER_ID>`. |
| A previously removed node cannot rejoin | Its data directory still holds the old Raft state. | Stop Vault on that node, delete its data directory, restart it, join again and unseal. |
| `vault operator raft join` fails with "node is already initialized" | The node already has its own Raft state from a previous initialization. | Only wipe the data directory if that state is disposable; otherwise do not add the node to this cluster. |
| `permission denied` on `sys/storage/raft/autopilot/configuration` | Token lacks `raft-operator`, or only `read` was granted and an update was attempted. | Check `vault token capabilities sys/storage/raft/autopilot/configuration`; issue a token with both policies from step 8. |
| Disk full on one node (`no space left on device` in the logs) | Raft log growth or snapshots filled the data volume. | Free space or grow the volume immediately; that node cannot participate in the quorum until writes succeed. Alert on disk usage of `/vault/data`. |

## Security notes

- **Least privilege.** Applications never talk to `sys/storage/raft/*`. Only a short-lived
  operator token carries [`raft-operator.hcl`](policies/raft-operator.hcl); monitoring gets
  [`health-reader.hcl`](policies/health-reader.hcl). `sudo` appears only on `sys/step-down`, the
  one endpoint Vault documents as requiring it.
- **Bootstrap root token.** Use it for `init` and policy creation, then revoke it. Root tokens
  should only be recreated through `vault operator generate-root` (see
  [`operations/rekey/`](../rekey/README.md)).
- **Unseal shares.** Split across custodians, never stored on the Vault hosts, never in the same
  vault as the backups. Five shares with threshold three means any three custodians can unseal
  and any two cannot.
- **Network exposure.** Terminate client TLS on the nodes (or a load balancer in passthrough
  mode), never expose `:8201` outside the cluster, and restrict `:8200` to known clients. Keep
  `tls_min_version = "tls12"` or higher.
- **Audit before go-live.** Enable at least two audit devices (one remote) before serving real
  secrets — see [`operations/audit/`](../audit/README.md).
- **Memory hygiene.** Keep `disable_mlock = false` in production and give the service
  `CAP_IPC_LOCK` (the systemd unit does). The local lab configs set `disable_mlock = true` only
  because they run on a laptop.
- **Backups are not optional.** Quorum protects against node failure, not against operator error
  or a bad write; follow [`operations/snapshot-restore/`](../snapshot-restore/README.md) and
  restore into an isolated cluster to prove the backups work.
- **Enterprise boundary.** Multi-region disaster recovery and multi-tenant isolation are
  **Vault Enterprise** features and live under `operations/enterprise/`; nothing in this folder
  depends on them.

## Related

- Runnable local lab: [`examples/basic/README.md`](examples/basic/README.md)
- Policies: [`policies/raft-operator.hcl`](policies/raft-operator.hcl),
  [`policies/health-reader.hcl`](policies/health-reader.hcl)
- Config: [`config/vault.hcl`](config/vault.hcl), [`config/vault.service`](config/vault.service),
  [`config/local-lab/node-1.hcl`](config/local-lab/node-1.hcl)
- Verification: [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling operations topics: [snapshot and restore](../snapshot-restore/README.md) ·
  [auto-unseal](../auto-unseal/README.md) · [rekey](../rekey/README.md) ·
  [audit devices](../audit/README.md) · [telemetry](../telemetry/README.md) ·
  [upgrades](../upgrades/README.md) · [hardening](../hardening/README.md) ·
  [incident runbooks](../runbooks/README.md)
- Background: [`vault-core`](../../vault-core/README.md)
- Use cases: [H1.1 Raft HA production cluster](../../use-cases/heavy/H1.1-raft-ha-production-cluster.md) ·
  [C1.12 Raft snapshot and restore](../../use-cases/common/C1.12-raft-snapshot-and-restore.md)
- **Vault Enterprise:** [multi-region disaster-recovery failover](../enterprise/dr-replication/README.md)
