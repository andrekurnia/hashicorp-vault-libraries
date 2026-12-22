# raft-ha — basic walkthrough (three-node local lab)

This walkthrough builds a **three-node Vault OSS Raft cluster on 127.0.0.1** using the
configuration files in [`../../config/local-lab/`](../../config/local-lab/node-1.hcl), initializes
it, joins two more nodes, tunes autopilot, issues a least-privilege operator token and rehearses
a failover.

**Local lab only.** It runs three Vault processes on loopback with TLS disabled and data under
`/tmp/vault-lab`; it is for local development only and must never be copied to a real
deployment. The production reference is [`../../config/vault.hcl`](../../config/vault.hcl) with
TLS, unique hostnames and persistent storage.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`), `curl`, and four terminals.
- Six free local ports: `8200/8201` (node-1), `8210/8211` (node-2), `8220/8221` (node-3).
- A clean shell with no leftover Vault environment, and no old lab data:

  ```bash
  unset VAULT_ADDR VAULT_TOKEN
  rm -rf /tmp/vault-lab
  mkdir -p /tmp/vault-lab
  ```

- Run every command from this directory (`operations/raft-ha/examples/basic/`), so the relative
  paths to `../../config/` and `../../policies/` resolve.

## Step 1 — start node 1 (terminal 1)

Node 1 has no `retry_join` block: it bootstraps the cluster.

```bash
vault server -config=../../config/local-lab/node-1.hcl
```

## Step 2 — initialize and unseal node 1 (terminal 2)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
vault status                                   # Initialized: false, Sealed: true

# 5 shares, threshold 3. Record the printed Unseal Keys and Initial Root Token out-of-band
# (a password manager); never paste them into shared shells, tickets or this repository.
vault operator init -key-shares=5 -key-threshold=3

export VAULT_TOKEN="<ROOT_TOKEN>"
vault operator unseal "<UNSEAL_KEY_1>"
vault operator unseal "<UNSEAL_KEY_2>"
vault operator unseal "<UNSEAL_KEY_3>"
vault status                                   # Sealed: false, HA Mode: active
```

Nothing is joined yet: `vault operator raft list-peers` lists only `node-1`.

## Step 3 — start node 2, which joins through `retry_join` (terminal 3)

```bash
vault server -config=../../config/local-lab/node-2.hcl
```

Node 2 contacts `http://127.0.0.1:8200` on its own and is added to the cluster as a **sealed**
peer. It stays sealed until it receives the same unseal shares as node 1. Back in terminal 2:

```bash
export UNSEAL_ADDR="http://127.0.0.1:8210"
VAULT_ADDR="$UNSEAL_ADDR" vault operator unseal "<UNSEAL_KEY_1>"
VAULT_ADDR="$UNSEAL_ADDR" vault operator unseal "<UNSEAL_KEY_2>"
VAULT_ADDR="$UNSEAL_ADDR" vault operator unseal "<UNSEAL_KEY_3>"
VAULT_ADDR="$UNSEAL_ADDR" vault status         # Sealed: false, HA Mode: standby

vault operator raft list-peers                 # node-1 leader, node-2 voter (or non-voter briefly)
```

A freshly joined node starts as a non-voter and autopilot promotes it after
`server_stabilization_time` (10s by default). If the `Voter` column shows `false`, wait a few
seconds and run `list-peers` again.

## Step 4 — start node 3 and join it manually (terminal 4)

Node 3's config has no `retry_join` block on purpose, so the explicit join command is shown here.

```bash
vault server -config=../../config/local-lab/node-3.hcl
```

In terminal 2, run `vault operator raft join` **against the joining node**, then unseal it:

```bash
VAULT_ADDR="http://127.0.0.1:8220" vault operator raft join http://127.0.0.1:8200
VAULT_ADDR="http://127.0.0.1:8220" vault operator unseal "<UNSEAL_KEY_1>"
VAULT_ADDR="http://127.0.0.1:8220" vault operator unseal "<UNSEAL_KEY_2>"
VAULT_ADDR="http://127.0.0.1:8220" vault operator unseal "<UNSEAL_KEY_3>"
VAULT_ADDR="http://127.0.0.1:8220" vault status  # Sealed: false, HA Mode: standby
```

## Step 5 — inspect the cluster

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
vault operator raft list-peers                 # 3 peers, all voter=true
vault operator members                         # active node plus the peers it heard from
vault read sys/health                          # standby: false on the active node

# HTTP status per node: exactly one 200 (active) and two 429 (standby).
for port in 8200 8210 8220; do
  printf '127.0.0.1:%s -> HTTP %s\n' "$port" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/v1/sys/health")"
done
```

Tune autopilot for the three-voter cluster. `set-config` resets any flag you omit to its
default, so pass all of them:

```bash
vault operator raft autopilot set-config \
  -cleanup-dead-servers=true \
  -min-quorum=3 \
  -server-stabilization-time=10s \
  -last-contact-threshold=10s \
  -dead-server-last-contact-threshold=24h \
  -max-trailing-logs=1000

vault operator raft autopilot get-config
```

## Step 6 — issue a least-privilege operator token and rehearse a failover

```bash
vault policy write raft-operator ../../policies/raft-operator.hcl
vault policy write health-reader ../../policies/health-reader.hcl

# Short-lived operator token: 30 minute TTL, hard cap of 2 hours.
vault token create \
  -policy=raft-operator -policy=health-reader \
  -ttl=30m -max-ttl=2h \
  -display-name=raft-ops \
  -field=token > /tmp/raft-ops-token

export VAULT_TOKEN="$(cat /tmp/raft-ops-token)"
vault token lookup                             # ttl=30m, policies=[health-reader raft-operator]

# Least privilege: raft-operator can tune autopilot but cannot read or restore snapshots.
vault token capabilities sys/storage/raft/autopilot/configuration   # [read update]
vault token capabilities sys/storage/raft/remove-peer              # [update]
vault token capabilities sys/storage/raft/snapshot                 # [deny]
vault token capabilities sys/policy                                # [deny]

# Hand leadership to a standby, then confirm another node became the active one.
vault operator step-down
for port in 8200 8210 8220; do
  printf '127.0.0.1:%s -> HTTP %s\n' "$port" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/v1/sys/health")"
done
```

After a few seconds the `200` moves to a different port: one of the standbys won the Raft
election. The operator token still works because it is a Vault token stored in the replicated
data, not tied to one node.

## Step 7 — verify

Run the read-only checks from [`../../verify.sh`](../../verify.sh) against node 1 with the
operator token still exported:

```bash
bash ../../verify.sh
```

Expected: `[OK] node is unsealed`, `[OK] 3 voting peers reported`, autopilot `cleanup_dead_servers
true` / `min_quorum 3`, and `[OK] autopilot reports the cluster healthy`.

## Step 8 — rotate / revoke / tear down

Revoking the operator token, rotating keys and certificates, removing a peer and wiping the lab
are all in [`../../rotate-revoke.md`](../../rotate-revoke.md). For the lab, stop the three
`vault server` processes with `Ctrl+C` in terminals 1, 3 and 4, then remove the lab data:

```bash
unset VAULT_ADDR VAULT_TOKEN UNSEAL_ADDR
rm -rf /tmp/vault-lab /tmp/raft-ops-token
```

## What just happened

- **Quorum math:** three voters tolerate one failure (quorum is 2). That is why node 1 can be
  unsealed alone, while a write needs at least two unsealed voters.
- **Join before unseal:** nodes 2 and 3 were added to the Raft configuration while still sealed.
  They hold a copy of the encrypted log, but cannot serve requests until unsealed with three
  shares — the same shares, because all nodes share one barrier.
- **One initialization only:** only node 1 ran `vault operator init`. Running `init` on a node
  that is supposed to join would create a second, unrelated cluster.
- **Autopilot guard rails:** `min_quorum=3` stops autopilot from removing a dead server when the
  removal would leave the cluster unable to tolerate another failure.
- **Least privilege:** the operator token can only inspect Raft state, tune autopilot, remove a
  peer and step down. It cannot read secrets, read snapshots or edit policies, so a leaked
  operator token cannot exfiltrate data — and it expires in 30 minutes.
