# Runbook: lost or permanently failed Vault node (integrated storage / Raft)

Severity guide: **SEV1** if quorum is lost; **SEV2** if a node is permanently lost but quorum
holds; **SEV3** for removing a long-dead non-voting peer.

All values are placeholders (`<SERVER_ID>`, `<PEER_ADDRESS>`, `<NODE_ID>`, `<VAULT_ADDR>`).

## Triggers

- A Vault host is unreachable (hardware failure, instance terminated, disk lost, network
  partition lasting longer than the outage window).
- `vault operator raft list-peers` shows a voter that never answers, or Raft leader elections
  flap.
- Alerts on unavailable voters, failed Raft heartbeats, or request failures across the cluster.

## Diagnosis

Run against a healthy node (usually the active one):

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
vault status
vault operator raft list-peers
vault read sys/health
```

On the host that is still reachable (if any):

```bash
journalctl -u vault -n 100 --no-pager
```

Determine:

1. **Which node is gone** — `Node` (the node ID) and `Address` of the dead peer.
2. **Quorum math** — a Raft cluster of `N` voters tolerates `floor((N-1)/2)` failures:
   - 3 voters: 1 failure tolerated (2 of 3 needed).
   - 5 voters: 2 failures tolerated (3 of 5 needed).
   - 2 voters: 0 failures tolerated — a 2-node Raft cluster is never a production shape; fix the
     topology in a change window.
3. **Whether the missing node is truly gone** — a reboot, upgrade or short network partition looks
   the same as a lost node until it returns.

## Decision points

| Situation | Decision |
| --- | --- |
| Node may return soon (reboot, patch, short partition) | Wait for it; do not remove a peer that is only temporarily down |
| Node is permanently gone and quorum is intact | Remove the dead peer, then add a replacement node |
| Quorum is lost (fewer than a majority of voters reachable) | Do not attempt peer removal — it requires quorum. Bring nodes back first; if they cannot be recovered, follow [`storage-corruption.md`](storage-corruption.md) to restore into a new cluster |
| Removed node is later repaired and wants back | Its Raft data must be deleted first; treat it as a brand-new node with a fresh `<NODE_ID>` |

## Mitigation

### Remove a permanently failed peer (quorum intact)

The current CLI takes the peer's node ID as a positional argument:

```bash
vault operator raft remove-peer <SERVER_ID>
vault operator raft list-peers
```

(Older Vault releases accepted `-address="<PEER_ADDRESS>"` instead of the positional node ID;
use whichever form matches your CLI, and verify with `vault operator raft remove-peer -help`.)

Removal only updates the Raft configuration. A removed node that is later brought back still holds
stale Raft state and **must have its Raft data directory wiped before it can join again**:

```bash
# ONLY on the removed node, ONLY after confirming it is the right host:
sudo systemctl stop vault
sudo rm -rf /vault/data/*
```

If the host is never coming back, wipe or decommission its disk through your normal process.

### Add a replacement node

1. Provision the host and install the same Vault version as the cluster (or the version the
   upgrade plan allows — see [`../../../upgrades/README.md`](../../../upgrades/README.md)).
2. Use a `<NODE_ID>` that has never been a member of this cluster.
3. Configure storage with a `retry_join` block pointing at the leader (see
   [`../../../raft-ha/config/vault.hcl`](../../../raft-ha/config/vault.hcl) and
   [`../../../hardening/config/vault-hardened.hcl`](../../../hardening/config/vault-hardened.hcl)
   for the TLS listener and `cluster_address`).
4. Start Vault and unseal it with the cluster's unseal material (Shamir shares or auto-unseal).
5. The node joins as a non-voter; Vault promotes it once it has caught up. Confirm with
   `vault operator raft list-peers`.

### Planned replacement without downtime

Add the new node first, wait until it is a healthy voter, then remove the old peer. This keeps
quorum at every step and is the preferred path when the old node is still reachable but doomed.

## Verification

```bash
vault operator raft list-peers     # expected voter count, one leader, dead peer gone or added peer healthy
vault status                       # every node: Sealed false
vault read sys/health              # active node reports standby=false
```

- A write with a scoped token succeeds (for example a `patch` on a non-production KV path).
- Metrics show all expected voters active; alerts clear.
- Take a fresh snapshot after the topology change (see
  [`../../../snapshot-restore/README.md`](../../../snapshot-restore/README.md)).

## Communication and evidence

- Record: dead node ID and address, quorum state at each step, time of `remove-peer`, identity of
  the replacement node, and who approved removal.
- Keep the failed node's disk image or Raft data directory if it may be needed for forensics or
  recovery.
- Note whether the loss affected availability and for how long; schedule a post-incident review
  covering replacement capacity and cluster size (odd voter counts of 3 or 5).
