# auto-unseal — rotate, revoke and tear down

Every command below is destructive or state-changing. Run them deliberately. Recovery-key
operations (`rekey`, `generate-root`, seal migration) are authorized by a quorum of recovery
keys, not by a policy; token, policy and lease changes need an operator or root token.

```bash
export VAULT_ADDR="https://<NODE_HOSTNAME>:8200"
export VAULT_TOKEN="<OPERATOR_OR_ROOT_TOKEN>"
```

## 1. Rotate the cloud KMS key

No Vault command is needed: rotate the key in the cloud service and Vault keeps working as long
as key versions that wrapped existing data stay usable.

- **AWS KMS:** enable automatic key rotation on the key or rotate manually. KMS retains old key
  versions for decryption; Vault decrypts existing data with the version that wrapped it and
  encrypts new data with the current version.
- **Azure Key Vault:** configure a rotation policy on the key; Vault stores the key metadata
  with the wrapped data and picks up newly rotated key versions.
- **GCP Cloud KMS:** scheduled or manual rotation is supported, but **old key versions must not
  be disabled or destroyed** — Vault still needs them to decrypt older data.

Also rotate the node's cloud identity at the cloud level (new IAM role session, federated
credential, managed identity assignment or service account key) and remove the old credential.

```bash
# Confirm Vault is still unsealing with the rotated key (run on the node's address).
vault status                          # Sealed: false, Seal Type: awskms
sudo systemctl restart vault          # optional restart drill: node must come back unsealed
vault status                          # Sealed: false again, no operator unseal
```

**Never schedule deletion of the key for a cluster you still need.** If the key is permanently
destroyed, the cluster and its snapshots are unrecoverable.

## 2. Rotate the recovery keys (re-split the shares)

Recovery keys are rotated with `vault operator rekey -target=recovery`; the current recovery keys
authorize the new share set. Five shares with a threshold of three is the recommended shape.

```bash
# Step 1 — initialize the rekey. Prints a NONCE. Run once, on the active node.
vault operator rekey -init -target=recovery -key-shares=5 -key-threshold=3

# Step 2 — three current recovery key holders each run (prompted for their recovery key):
vault operator rekey -target=recovery -nonce="<NONCE>"

# Status and cancellation of an in-flight attempt:
vault operator rekey -status
vault operator rekey -cancel
```

Add `-verify` to the `-init` command to run a verification round: after the threshold of old
recovery keys is submitted, Vault returns the new recovery keys once and issues a verification
nonce; new-key holders then confirm with
`vault operator rekey -verify -nonce="<VERIFICATION_NONCE>"`. API equivalents:
`/sys/rekey-recovery-key/init`, `/sys/rekey-recovery-key/update`, `/sys/rekey-recovery-key/verify`.
Full flow and PGP options: [`../rekey/rotate-revoke.md`](../rekey/rotate-revoke.md).

## 3. Rotate the root token with recovery keys

On an auto-unseal cluster, `vault operator generate-root` is authorized by three recovery keys
instead of unseal keys:

```bash
# Step 1 — start the attempt. Prints NONCE, OTP and progress. Keep the OTP secret.
vault operator generate-root -init

# Step 2 — three recovery key holders each submit their share (piped to hide it from the screen):
echo "<RECOVERY_KEY>" | vault operator generate-root -nonce="<NONCE>" -

# Step 3 — decode the encoded token printed after the quorum was reached:
vault operator generate-root -decode="<ENCODED_TOKEN>" -otp="<OTP>"
# The decoded value is the NEW root token. Use it once to create what you need, then:

# Step 4 — revoke the old root token.
vault token revoke "<OLD_ROOT_TOKEN>"
```

`vault operator rotate` (the storage encryption key rotation) and `vault operator rekey` without
`-target=recovery` are still available on an auto-unseal cluster; the former rotates the
encryption key at the next term, the latter is authorized by the recovery quorum. See
[`../rekey/rotate-revoke.md`](../rekey/rotate-revoke.md).

## 4. Migrate the seal away from the cloud KMS

Moving to Shamir, or to a different cloud KMS, uses the same documented `-migrate` procedure with
a brief cluster-wide downtime. The current recovery keys (or Shamir shares) authorise the
migration and become the recovery keys — or unseal keys — of the new seal. Take a snapshot first,
migrate one standby at a time with `vault operator unseal -migrate "<RECOVERY_KEY>"`, step down
the active node, then update and restart each node. Details are in
[`README.md`](README.md) and [`../snapshot-restore/README.md`](../snapshot-restore/README.md).

## 5. Revoke leases

If an operator credential or node identity is suspected compromised, revoke the dynamic
credentials issued in that window:

```bash
vault lease lookup "<LEASE_ID>"
vault lease renew -increment=30m "<LEASE_ID>"        # only if the credential is still needed
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix database/creds/app-readonly   # every lease under one role prefix
```

## 6. Revoke tokens

```bash
# Short-lived example tokens: revoke with their own value.
export VAULT_TOKEN="$(cat /tmp/seal-monitor-token)"
vault token revoke -self

export VAULT_TOKEN="$(cat /tmp/seal-breakglass-token)"
vault token revoke -self

# Operator view: list accessors and revoke by accessor (needs sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<ACCESSOR>"
vault token revoke "<TOKEN_TO_REVOKE>"
vault token revoke -prefix "auth/approle/login/"
```

A break-glass `seal-operator` token is single-incident: revoke it as soon as the incident is
closed, even if its 15 minute TTL has not expired.

## 7. Remove the example policies and retired nodes

```bash
vault policy delete seal-status-reader
vault policy delete seal-operator
vault policy list
```

Retiring a node that used auto-unseal: remove it from the Raft cluster first
(`vault operator raft remove-peer <SERVER_ID>`), stop Vault, wipe its data directory, then
detach or delete its cloud identity so nothing else can call the KMS key with it. Retiring the
whole cluster: destroy every node's data, then follow your cloud process to schedule deletion of
the KMS key — only after your retention obligations are met.

For the single-node example, stop the process and remove local traces:

```bash
sudo systemctl stop vault
unset VAULT_ADDR VAULT_TOKEN
rm -f /tmp/seal-monitor-token /tmp/seal-breakglass-token
```

## 8. Verify the removals

```bash
vault policy list                              # seal-status-reader / seal-operator removed
vault token lookup "<REVOKED_TOKEN>"           # "Code: 403" / permission denied
vault read sys/seal-status                     # still unsealed, seal type unchanged
vault operator raft list-peers                 # remaining peers healthy (HA clusters)
bash verify.sh                                 # read-only checks pass for a current monitoring token
```

After rotating the KMS key or the cloud identity, also confirm that every node restarts
unsealed (`sudo systemctl restart vault` one node at a time, then `vault status`) with no
`vault operator unseal` step.
