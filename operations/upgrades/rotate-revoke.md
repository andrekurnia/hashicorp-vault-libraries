# upgrades — rotate, revoke and tear down

Everything below is destructive by design. Run it deliberately with an operator token (or the
dev-server root token) from a shell where `VAULT_ADDR` points at the right cluster.

## 1. Rotate the upgrade and failover tokens

Upgrade tokens are short-lived (1h TTL / 4h cap). Failover tokens should live minutes only. If a
token must outlive its TTL mid-window, issue a replacement and revoke the old one **by accessor**
(accessors can be read without exposing the token value).

```bash
# 1. Record the old accessors while the token files still exist.
vault token lookup -format=json "$(cat /tmp/upgrade-operator-token)" | grep -E '"(accessor|display_name|ttl)"'
# For a failover token (issued only for a planned step-down):
# vault token lookup -format=json "$(cat /tmp/ha-failover-token)" | grep -E '"(accessor|display_name|ttl)"'

# 2. Issue replacements with explicit TTLs.
vault token create -policy=upgrade-operator -ttl=1h -max-ttl=4h \
  -display-name=upgrade-operator -field=token > /tmp/upgrade-operator-token.new

# 3. Revoke the previous token by accessor and swap the files.
vault token revoke -accessor "<OLD_UPGRADE_ACCESSOR>"
mv /tmp/upgrade-operator-token.new /tmp/upgrade-operator-token
```

When the upgrade window closes, revoke the upgrade token outright (below) rather than rotating
it. Revoke a failover token immediately after the planned step-down completes.

## 2. Revoke leases

Upgrade work creates no leases of its own, but any dynamic credentials or tokens issued during
the window can be revoked explicitly:

```bash
# Revoke one lease (tokens and dynamic secrets are leases).
vault lease revoke "<LEASE_ID>"

# Revoke every lease under a prefix, e.g. all credentials from one database role.
vault lease revoke -prefix database/creds/<ROLE_NAME>
```

After a **rollback by snapshot restore**, leases and tokens created after the snapshot no longer
exist in the restored cluster; rotate any real credential that was issued in that window.

## 3. Revoke tokens

```bash
# List token accessors (requires sudo on auth/token/accessors; the dev root token has it).
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke a single token by accessor — no need to know the token value.
vault token revoke -accessor "<ACCESSOR>"

# Or revoke by token value while you still hold it.
vault token revoke "$(cat /tmp/upgrade-operator-token)"
vault token revoke "$(cat /tmp/ha-failover-token)"
```

## 4. Remove policies and upgrade artefacts

```bash
# Policies (only after every token bound to them has been revoked).
vault policy delete upgrade-operator
vault policy delete ha-failover-operator

# Snapshot and backups taken for the upgrade: remove them only after the rollback window closes.
# They contain the encrypted data store — delete securely, do not just move them to a share.
rm -f pre-upgrade-<DATE>.backup
# On each node:
#   sudo rm -rf /etc/vault.d.pre-upgrade-<DATE>
#   sudo rm -f /root/vault-<OLD_VERSION>            # staged previous binary, once out of window

# Confirm policies are gone.
vault policy list
```

If a planned failover was performed with `vault operator step-down`, no persistent state is left
behind by the command itself: the former active node remains a standby and can re-acquire
leadership later. Verify the cluster has an active node and a healthy peer list:

```bash
vault status | grep -E 'HA Mode|Version|Sealed'
vault operator raft list-peers
```

## 5. Verify the removal

```bash
vault policy list                                  # upgrade-operator / ha-failover-operator gone
vault token lookup "<OLD_TOKEN>"                   # Code: 403, permission denied (expected)
vault list auth/token/accessors | grep "<OLD_ACCESSOR>" || echo "accessor gone"
bash ./verify.sh                                   # policy checks now report [FAIL]
```

## 6. Rollback instead of forward (not a teardown, but the reverse of an upgrade)

Vault has no automatic rollback; this is the documented reverse procedure. Run it only as a
deliberate decision, with the previous binary and the pre-upgrade snapshot at hand.

```bash
# On every node, in this order: stop -> previous binary -> restore config -> start -> unseal.
sudo systemctl stop vault
# install <OLD_VERSION> over the existing binary, then re-apply the mlock capability:
sudo setcap cap_ipc_lock=+ep $(command -v vault)
sudo systemctl start vault

# On the first node started, restore the pre-upgrade snapshot (accepted immediately, completes
# in the background — wait for "post-unseal setup complete" in the logs before resuming work):
vault operator raft snapshot restore pre-upgrade-<DATE>.backup

# Unseal, then verify the version went back.
vault operator unseal "<UNSEAL_KEY>"
vault status | grep Version
```

## 7. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Storage is in memory, so policies,
tokens and version history are discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR
rm -f /tmp/upgrade-operator-token /tmp/upgrade-operator-token.new /tmp/ha-failover-token
```
