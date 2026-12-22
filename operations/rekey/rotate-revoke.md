# rekey — rotate, revoke and recover

Commands here change key material, tokens or leases. Run them from a controlled workstation
against the active node. Key ceremonies (`rekey`, `generate-root`) are authorized by a quorum of
current unseal keys — or recovery keys on an auto-unseal cluster — and cannot be completed with
a token alone. Token, lease and policy changes need an operator or root token.

```bash
export VAULT_ADDR="https://<ACTIVE_NODE_HOSTNAME>:8200"
export VAULT_TOKEN="$(cat /tmp/rekey-ops-token)"     # or a root token for policy cleanup
```

## 1. Rotation schedule

| Material | Trigger | Mechanism |
| --- | --- | --- |
| Unseal key shares (Shamir) | Holder change, suspected share exposure, annual policy cycle | `vault operator rekey -init ... -verify` |
| Recovery keys (auto-unseal) | Same as above | `vault operator rekey -target=recovery -init ... -verify` |
| Storage encryption key | Scheduled interval / operation count, or suspected storage exposure | automatic via `sys/rotate/config`; manual `vault operator rotate` |
| Root token | Lost token, leak, or post-incident replacement | `vault operator generate-root`, then revoke the old root |
| Operator tokens, leases | End of every rotation window; incident response | `vault token revoke`, `vault lease revoke` |

Take an encrypted snapshot **before** any key ceremony
([`../snapshot-restore/README.md`](../snapshot-restore/README.md)). Remember that a snapshot
taken before a rekey is unsealed with the **old** shares.

## 2. Rotate unseal key shares (Shamir)

```bash
# Start, with a verification round. Prints the Nonce. Run once.
vault operator rekey -init -key-shares=5 -key-threshold=3 -verify

# Three current holders each submit their share (prompted, or piped via "-"):
echo "<UNSEAL_KEY_1>" | vault operator rekey -nonce="<NONCE>" -
echo "<UNSEAL_KEY_2>" | vault operator rekey -nonce="<NONCE>" -
echo "<UNSEAL_KEY_3>" | vault operator rekey -nonce="<NONCE>" -

# Phase one returns the NEW shares and a Verification Nonce. Commit with three NEW shares:
echo "<NEW_UNSEAL_KEY_1>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -
echo "<NEW_UNSEAL_KEY_2>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -
echo "<NEW_UNSEAL_KEY_3>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -

vault operator rekey -status            # no attempt in progress
```

Encrypt the new shares to holders' PGP keys so plaintext never crosses a terminal or ticket:

```bash
vault operator rekey -init -key-shares=5 -key-threshold=3 -verify \
  -pgp-keys="<PGP_KEY_FILE_1>,<PGP_KEY_FILE_2>,<PGP_KEY_FILE_3>,<PGP_KEY_FILE_4>,<PGP_KEY_FILE_5>"

# Optional: store the PGP-encrypted new shares in core storage as a safety net. Only applies
# when PGP keys are used. Retrieve once, distribute, then delete the vault-side copy.
vault operator rekey -init -key-shares=5 -key-threshold=3 -pgp-keys="<PGP_KEY_FILES>" -backup
vault operator rekey -backup-retrieve
vault operator rekey -backup-delete
```

Cancel an in-flight attempt (for example a holder is unavailable):

```bash
vault operator rekey -status
vault operator rekey -cancel
```

Cancelling during the verification round discards the pending change and leaves the **current**
shares valid. After the verification round completes, only the new shares work.

### Recovery keys on auto-unseal clusters

```bash
vault operator rekey -target=recovery -init -key-shares=5 -key-threshold=3 -verify
echo "<RECOVERY_KEY_1>" | vault operator rekey -target=recovery -nonce="<NONCE>" -
echo "<RECOVERY_KEY_2>" | vault operator rekey -target=recovery -nonce="<NONCE>" -
echo "<RECOVERY_KEY_3>" | vault operator rekey -target=recovery -nonce="<NONCE>" -
# Phase two: holders of the NEW recovery keys confirm with -target=recovery -verify.
```

API equivalents: `/sys/rekey/init` (`POST` to start, `GET` for progress, `DELETE` to cancel),
`/sys/rekey/update`, `/sys/rekey/verify`, `/sys/rekey/backup`; recovery mirrors under
`/sys/rekey-recovery-key/`. A JSON payload for `init` is in
[`config/rekey-init.json`](config/rekey-init.json).

## 3. Rotate the storage encryption key

```bash
vault operator key-status                     # record current term, install_time, encryptions
vault read sys/rotate/config
vault write sys/rotate/config @config/rotate-config.json
vault read sys/rotate/config                  # interval 2160h, max_operations 1000000000, enabled true
vault operator rotate                         # installs a new key in the key ring
vault operator key-status                     # term incremented; install_time updated
```

- `interval` accepts a duration (minimum `24h`); `max_operations` has a minimum of `1000000`;
  `enabled=false` pauses automatic rotation without deleting the policy. Vault has also rotated
  automatically before 2^32 encryptions since 1.7.
- `vault operator rotate` needs `update` + `sudo` on `sys/rotate`; reading or writing
  `sys/rotate/config` and reading `sys/key-status` need no `sudo`.
- Rotation adds a key; older keys stay in the key ring to decrypt older data, so existing data
  is not re-encrypted at once.

## 4. Rotate the root token

```bash
# No token needed for these calls; a quorum of current unseal keys authorizes them.
vault operator generate-root -init                 # prints <NONCE> and <OTP>

echo "<UNSEAL_KEY_1>" | vault operator generate-root -nonce="<NONCE>" -
echo "<UNSEAL_KEY_2>" | vault operator generate-root -nonce="<NONCE>" -
echo "<UNSEAL_KEY_3>" | vault operator generate-root -nonce="<NONCE>" -     # prints <ENCODED_TOKEN>

vault operator generate-root -decode="<ENCODED_TOKEN>" -otp="<OTP>"         # prints <NEW_ROOT_TOKEN>
```

On an auto-unseal cluster, holders submit `<RECOVERY_KEY_*>` instead of unseal keys. Use the new
root token to mint the operator tokens or policies you need, then revoke both the old and the
new root token:

```bash
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token lookup
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token revoke "<OLD_ROOT_TOKEN>"
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token revoke -self
```

Stuck or abandoned attempt: `vault operator generate-root -status`, then
`vault operator generate-root -cancel`.

## 5. Revoke operator tokens and leases

```bash
# End of the rotation window: the operator token revokes itself.
vault token revoke -self

# Incident response with an operator token holding sudo on auth/token/accessors:
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<ACCESSOR>"
vault token revoke "<TOKEN_TO_REVOKE>"

# Dynamic credentials issued in a compromise window:
vault lease lookup "<LEASE_ID>"
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix database/creds/<ROLE_NAME>
```

## 6. Emergency playbooks

- **One share leaked, quorum intact:** run a full rekey with `-verify` immediately (the exposed
  share is useless once the ceremony commits), record the incident, review
  [`../audit/README.md`](../audit/README.md) for use of that share, and consider root token
  rotation if the share was held alongside a token.
- **Root token leaked:** `generate-root` with a key quorum, revoke the leaked root token, revoke
  tokens/leases created during the exposure window, review audit logs.
- **Fewer than `threshold` shares available (quorum lost):** the node cannot be unsealed and
  rekey cannot complete. Restore the latest snapshot into a freshly initialized cluster with a
  new key set ([`../snapshot-restore/README.md`](../snapshot-restore/README.md)); the restored
  data keeps its old root key inside the snapshot, so it unseals with the shares that were
  current when the snapshot was taken.
- **Old snapshots still in retention:** keep the previous share set in escrow only until every
  pre-rekey snapshot has expired, then destroy it; or re-baseline snapshots right after a rekey.

## 7. Cleanup

```bash
# Keep the policy if more rotation windows are planned; otherwise remove it.
vault policy delete rekey-operator
vault policy list

# Lab teardown (never run against a real cluster):
unset VAULT_ADDR VAULT_TOKEN
rm -f /tmp/rekey-ops-token
rm -rf /tmp/vault-rekey-lab
```

## 8. Verify the result

```bash
vault operator key-status                 # term reflects the rotation
vault read sys/rotate/config              # expected interval / max_operations / enabled
vault operator rekey -status              # no rekey attempt in progress
vault token lookup "<OLD_ROOT_TOKEN>"     # 403 after rotation
VAULT_TOKEN="$(cat /tmp/rekey-ops-token)" bash verify.sh
```

After a rekey, also confirm the new share set works before filing the change as complete: on a
test restore or a maintenance unseal of one standby node, unseal with three **new** shares and
verify the node returns to `Sealed: false`.
