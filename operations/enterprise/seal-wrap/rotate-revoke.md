# Rotation and revocation — Vault Enterprise seal wrap and HSM sealing

This runbook covers rotating the credentials and keys used by the seal-wrap
example and removing what it created. It applies to a Vault Enterprise Plus
(HSM) cluster. Recovery-key rotation is a human ceremony: follow
`config/rekey-ceremony-checklist.md` and never paste key shares, nonces, OTPs,
PINs, or tokens into tickets or logs.

All commands are templates. Run the destructive ones only inside an approved
change window against a cluster you intend to change.

## 1. Rotate the recovery keys

Recovery keys authorize `generate-root`, rekey, and other recovery operations on
an HSM-sealed cluster. They are separate from the HSM-protected root key. Rotate
them with the recovery-key rekey ceremony:

```bash
# Check nothing is already in progress
vault operator rekey -target=recovery -status

# Initialize: 5 shares, threshold 3, PGP-encrypted, backup stored, verification on
vault operator rekey \
  -target=recovery \
  -init \
  -key-shares=5 \
  -key-threshold=3 \
  -pgp-keys="<PGP_KEY_FILE>" \
  -verify \
  -backup
```

Each holder of an old recovery key submits one share against the returned
`<NONCE>` (the CLI prompts for `Key #N`; paste interactively):

```bash
vault operator rekey -target=recovery -nonce="<NONCE>"
```

With `-verify`, the recovery key is not actually rotated until the holders of
the new shares pass verification against `<VERIFICATION_NONCE>`:

```bash
vault operator rekey -target=recovery -verify -nonce="<VERIFICATION_NONCE>"
```

Then retrieve/delete the PGP-encrypted backup and confirm completion:

```bash
vault operator rekey -target=recovery -backup-retrieve
vault operator rekey -target=recovery -backup-delete
vault operator rekey -target=recovery -status
vault read sys/seal-status
```

To abort a ceremony before verification completes (old keys stay valid):

```bash
vault operator rekey -target=recovery -cancel
```

After success, destroy the old shares according to policy and update the
custody record with new holders and share indices only.

## 2. Rotate the HSM key labels and rewrap

Seal wrapping encrypts entries with the HSM key named by `key_label` (AES) and
`hmac_key_label` (HMAC). Rotation keeps the old keys able to decrypt until the
rewrap finishes.

1. Have the HSM administrator create new AES and HMAC keys with new labels, for
   example `vault-hsm-key-2026a` and `vault-hsm-hmac-key-2026a`. Keep the old
   keys (`vault-hsm-key`, `vault-hsm-hmac-key`) active and readable.
2. In each node's configuration (see `config/vault-pkcs11.hcl`), set the new
   labels as primary and the old labels as the decryption defaults:

   ```hcl
   seal "pkcs11" {
     # ... lib, slot, pin via VAULT_HSM_PIN ...
     key_label              = "vault-hsm-key-2026a"
     hmac_key_label         = "vault-hsm-hmac-key-2026a"
     default_key_label      = "vault-hsm-key"
     default_hmac_key_label = "vault-hsm-hmac-key"
   }
   ```

   Without `default_key_label`/`default_hmac_key_label`, entries wrapped with the
   old key may fail to decrypt after the primary labels change.
3. Restart Vault nodes (one at a time in an HA cluster) so they load the new
   seal configuration. Confirm each node is unsealed and healthy:

   ```bash
   vault status
   vault read sys/seal-status
   ```

4. Start the background rewrap (restricted endpoint: root or `sudo` on
   `sys/sealwrap/rewrap`; returns `202` when started, `200` if already running)
   and poll until it is done with no failures:

   ```bash
   vault write -f sys/sealwrap/rewrap
   vault read -format=json sys/sealwrap/rewrap | jq '{is_running, entries}'
   ```

   Repeat the read until `is_running` is `false` and `entries.failed` is `0`.
   Watch Vault server logs for progress messages. If `entries.failed` is
   non-zero, stop: restore the default labels to the correct old labels, restart,
   and re-run the rewrap.
5. Only after a clean rewrap, remove the `default_key_label`/
   `default_hmac_key_label` lines, restart nodes again, and have the HSM
   administrator disable or delete the old HSM keys according to HSM policy and
   backup requirements.

## 3. Rotate the root token

If the root token was used for the change window, create a replacement and
revoke the old one. Prefer short-lived operator tokens from
`policies/seal-wrap-operator.hcl` and `policies/rekey-operator.hcl` for routine
work.

```bash
vault token create -policy=root -ttl=1h -orphan
vault token revoke "<OLD_ROOT_TOKEN>"
```

Store the new root token in the approved secrets store, not in shell history or
files in this repository.

## 4. Revoke leases and tokens

List token accessors, then revoke the specific operator or bootstrap tokens by
accessor (after this, delete the local token files):

```bash
vault list -format=json auth/token/accessors | jq -r '.data.keys[]' | head -n 5
vault token revoke -accessor "<ACCESSOR>"
rm -f ./sealwrap-operator.token ./rekey-operator.token
```

Revoke any leases created during testing (for example dynamic secrets from a
wrapped database mount); the prefix depends on your mounts:

```bash
vault lease revoke -prefix kv-sealed/
```

(`kv-sealed/` is a KV v2 mount and has no leases; the command is shown for the
case where you applied `seal_wrap` to a lease-issuing engine such as
`database/` or `pki/`. Replace the prefix with that mount path.)

## 5. Remove the seal-wrapped mount

`seal_wrap` cannot be turned off on an existing mount; the only ways to remove
it are to migrate the data to a new mount without the option or to disable the
mount. Disabling deletes the data and its metadata.

```bash
# Preview what will be removed (names only, not values)
vault kv list kv-sealed/

# Irreversible: disables the mount and deletes its data
vault secrets disable kv-sealed/
```

If the data must be preserved, read it out through an approved process, mount a
replacement without the seal_wrap option (see `config/mount-sealwrap.json` with
`"seal_wrap"` removed, or `vault secrets enable -path=kv-plain -version=2 kv`),
write the data there, and only then disable `kv-sealed/`.

## 6. Remove policies and break-glass tokens

```bash
vault policy delete seal-wrap-operator
vault policy delete rekey-operator
```

Delete any token files from the operator workstation and confirm the operator
tokens were revoked in step 4.

## 7. Verify removal

```bash
vault secrets list -detailed | grep -E '^(Path|kv-sealed/)' || echo "[OK] kv-sealed/ is gone"
vault policy list | grep -E '^(seal-wrap-operator|rekey-operator)$' || echo "[OK] operator policies are gone"
vault operator rekey -target=recovery -status
```

Confirm:

- `kv-sealed/` no longer appears in `vault secrets list -detailed`;
- neither operator policy remains (or they are intentionally retained as
  templates for the next change window);
- no recovery rekey operation is in progress and the cluster is unsealed;
- if HSM keys were rotated, `vault read sys/sealwrap/rewrap` shows
  `is_running = false` and `entries.failed = 0`;
- the HSM administrator has retired old keys only after a clean rewrap and has
  confirmed a valid HSM key backup exists.

Finally run `bash verify.sh` from the topic root to confirm the remaining state
is healthy (it is read-only and never prints secrets).
