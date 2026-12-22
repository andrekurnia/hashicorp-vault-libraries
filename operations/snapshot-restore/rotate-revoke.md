# snapshot-restore — rotate, revoke and tear down

Every command below is destructive or state-changing. Run them deliberately. Snapshot save,
inspect and restore only need [`policies/snapshot-operator.hcl`](policies/snapshot-operator.hcl);
token/lease revocation and policy deletion need an operator or root token.

```bash
export VAULT_ADDR="https://<VAULT_ADDR>:8200"
export VAULT_TOKEN="<OPERATOR_OR_ROOT_TOKEN>"
```

## 1. Rotate snapshot encryption and retention

The archives written by [`config/raft-snapshot.sh`](config/raft-snapshot.sh) are encrypted with
`age`. Rotate the recipient on a schedule and when a custodian leaves:

```bash
# Create a new recipient key pair (the private key stays with the backup custodian, offline).
age-keygen -o age-<NEW_CUSTODIAN>.key          # prints the new public key: age1...

# Re-encrypt the archives you still need under the new recipient, then destroy the old ones.
for f in /var/backups/vault/raft-*.snap.age; do
  age -d -i age-<OLD_CUSTODIAN>.key "$f" | age -r "<NEW_AGE_RECIPIENT>" -o "${f%.age}.new.age"
  mv -f "${f%.age}.new.age" "$f"
done

# Update AGE_RECIPIENT in /etc/vault-snapshot.env (0640 root:vault-snapshot).
# Retire the old private key only after every archive encrypted to it has expired.
```

Retention is enforced by the script: archives older than `KEEP_DAYS` (default 14) are deleted
from `SNAPSHOT_DIR`. Offsite copies follow your backup tool's own retention. To destroy a
specific archive immediately (for example after a suspected exposure):

```bash
shred -u /var/backups/vault/raft-<TIMESTAMP>.snap.age
# Then expire the corresponding object versions in the offsite store and revoke the keys
# that protected them; a deleted local file is not a revoked backup.
```

Taking a fresh snapshot (manual run, same token and environment as the timer):

```bash
VAULT_CLIENT_TIMEOUT=10m vault operator raft snapshot save /var/backups/vault/raft-manual.snap
vault operator raft snapshot inspect /var/backups/vault/raft-manual.snap
age -r "<AGE_RECIPIENT>" -o /var/backups/vault/raft-manual.snap.age /var/backups/vault/raft-manual.snap
shred -u /var/backups/vault/raft-manual.snap
```

## 2. Rotate the snapshot operator token

The backup token is short-lived (`-ttl=30m -max-ttl=2h`). Issue a replacement, update the env
file, then revoke the old token by accessor so the value never has to be reproduced:

```bash
vault token create \
  -policy=snapshot-operator \
  -ttl=30m -max-ttl=2h \
  -display-name=snapshot-ops \
  -field=token > /tmp/snapshot-ops-token
# Install the new value into /etc/vault-snapshot.env as VAULT_TOKEN, then:

vault list -format=json auth/token/accessors | jq -r '.[]'   # listing accessors needs sudo
vault token revoke -accessor "<OLD_ACCESSOR>"
vault token revoke "<OLD_SNAPSHOT_OPERATOR_TOKEN>"           # if you still hold the value
rm -f /tmp/snapshot-ops-token
```

## 3. Rotate unseal keys and the storage encryption key

Both procedures live in [`operations/rekey/rotate-revoke.md`](../rekey/rotate-revoke.md).

```bash
# Re-split the unseal keys (run on the active node with a quorum of current shares).
vault operator rekey -init -key-shares=5 -key-threshold=3

# Rotate the storage encryption key (root-protected: update plus sudo on sys/rotate).
vault operator rotate
vault operator key-status
```

**Snapshots and rekey interact.** A snapshot taken before `vault operator rekey` still needs the
**old** unseal keys to be restored. After a completed rekey:

```bash
# 1. Take a fresh snapshot immediately and confirm it inspects cleanly.
vault operator raft snapshot save /var/backups/vault/raft-<TIMESTAMP>.snap
vault operator raft snapshot inspect /var/backups/vault/raft-<TIMESTAMP>.snap

# 2. Either destroy every pre-rekey archive, or keep the retired shares in escrow until
#    those archives expire. Never mix old shares with the new active key holder set.
```

## 4. Revoke leases

A restored cluster only knows the leases that existed at snapshot time. Leases issued after the
snapshot are gone from Vault, so the credentials they produced must be revoked at the backing
system, and any stale lease still present must be revoked explicitly:

```bash
vault lease lookup "<LEASE_ID>"
vault lease renew -increment=30m "<LEASE_ID>"        # only if the credential is still wanted
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix database/creds/app-readonly   # every lease under one role prefix
```

## 5. Revoke tokens that came back with the snapshot

Every token that existed at snapshot time is valid again on the restored cluster. After a
restore, list and revoke the ones you do not recognise or no longer need (root tokens included):

```bash
vault list -format=json auth/token/accessors | jq -r '.[]'   # needs sudo on auth/token/accessors
vault token revoke -accessor "<ACCESSOR>"
vault token revoke "<TOKEN_TO_REVOKE>"                       # e.g. the resurrected old root token
vault token lookup "<TOKEN_TO_REVOKE>"                       # expect "Code: 403" / permission denied

# Revoke every token issued under a role or path prefix.
vault token revoke -prefix "auth/approle/login/"
```

## 6. Remove and disable resources

```bash
# Remove the example policy from the cluster (source or restored target).
vault policy delete snapshot-operator
vault policy list

# Lab only: remove the demo KV mount and its data from the source cluster.
vault secrets disable secret/
vault secrets list
```

## 7. Destroy restore targets and temporary material

After a restore drill is verified, destroy the target so the copy of production data does not
outlive the exercise:

```bash
# On the restore host: stop Vault, then wipe its data directory and any temporary bootstrap notes.
sudo systemctl stop vault
sudo rm -rf /vault-restore/data
```

Destroy the notes holding the target's **temporary** unseal keys and root token from the fresh
initialization; they were overwritten by the restore and have no value afterwards. For the local
lab from [`examples/basic/README.md`](examples/basic/README.md), stop both `vault server` processes
with `Ctrl+C` and remove everything:

```bash
unset VAULT_ADDR VAULT_TOKEN
rm -rf /tmp/vault-snap-lab /tmp/snap-ops-token
```

## 8. Verify the removals

```bash
vault policy list                             # snapshot-operator no longer listed
vault token lookup "<REVOKED_TOKEN>"          # "Code: 403" / permission denied
vault operator raft list-peers                # cluster membership unchanged and healthy
vault lease lookup "<REVOKED_LEASE_ID>"       # "invalid lease" after revocation
ls -l /var/backups/vault                      # only archives inside the retention window remain
bash verify.sh                                # read-only checks still pass for a current operator token
```
