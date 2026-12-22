# Recovery-key rekey ceremony checklist (Vault Enterprise, HSM auto-unseal)

Use this checklist when rotating the **recovery keys** of a Vault Enterprise
cluster sealed with PKCS#11 (or any auto-unseal seal that supports recovery
keys). Recovery keys are separate from the HSM-protected root key: they are
required for recovery operations such as `generate-root`, rekey, and
recovery-seal changes. The root key itself is rotated inside the HSM, not by
this ceremony.

Placeholders used below: `<RECOVERY_KEY>`, `<NONCE>`, `<VERIFICATION_NONCE>`,
`<PGP_KEY_FILE>`, `<KEY_SHARE_HOLDER>`. Never write real key shares, nonces,
or PGP private keys into tickets, chat, or this repository.

## 0. Ground rules

- [ ] At least two authorized operators are present (dual control); one person
      drives the terminal, the others hold the old shares and confirm each step.
- [ ] The ceremony is recorded (screen share or terminal logging WITHOUT
      printing key shares) and the ticket references the change window.
- [ ] All old and new shares are distributed to separate holders; no single
      holder ever sees more than one share.
- [ ] The session recorder / terminal scrollback is cleared or excluded from
      logging before shares are typed interactively.
- [ ] If shares are generated with PGP encryption (`-pgp-keys`), each holder's
      public key file is present and verified by fingerprint BEFORE `-init`.
      Vault will not display plaintext shares when PGP keys are supplied.

## 1. Pre-flight checks

- [ ] Confirm seal type and cluster identity with a read-only status check:

  ```bash
  vault status
  vault read sys/seal-status
  ```

  Expect `type = pkcs11`, `initialized = true`, `sealed = false`, and
  `recovery_seal = true`. Record the cluster name and version in the ticket.

- [ ] Confirm no other rekey is already in progress:

  ```bash
  vault operator rekey -target=recovery -status
  ```

- [ ] Confirm the HSM is reachable and healthy (vendor tooling) before relying
      on any subsequent unseal or restart.
- [ ] Take a Raft snapshot and record its checksum. A rekey does not migrate
      data, but a snapshot is the rollback path for operator error.

## 2. Initialize the rekey

Decide the new share count and threshold. The defaults are 5 shares with a
threshold of 3; smaller thresholds weaken dual control, larger counts spread
custody. Example with 5 shares / 3 threshold, verification enabled, PGP
encryption, and a stored backup:

```bash
vault operator rekey \
  -target=recovery \
  -init \
  -key-shares=5 \
  -key-threshold=3 \
  -pgp-keys="<PGP_KEY_FILE>" \
  -verify \
  -backup
```

- [ ] Record the returned `<NONCE>` in the ceremony ticket (the nonce is not a
      secret but must match on every update).
- [ ] With `-verify`, Vault also returns a `<VERIFICATION_NONCE>`. Record it.
- [ ] Confirm every holder received exactly one encrypted share and that their
      PGP private key decrypts it, BEFORE submitting old shares. Do not ask
      holders to paste decrypted shares into the ticket.

## 3. Submit old recovery key shares

Each old share holder types one share when prompted, or supplies it via
`-nonce` plus the share on stdin. Repeat until the threshold is reached:

```bash
vault operator rekey -target=recovery -nonce="<NONCE>"
```

- [ ] The CLI prompts for `Key #N`; paste the old `<RECOVERY_KEY>` share
      interactively, never on a command line that is logged.
- [ ] When the threshold is met, Vault reports either the new encrypted shares
      (if no PGP keys / verification) or the verification phase.

## 4. Verification phase (only when initialized with -verify)

With `require_verification`, the recovery key is **not actually rotated** until
the verification step completes successfully. Vault now asks for shares of the
NEW recovery key (decrypted by their holders and re-entered) along with the
`<VERIFICATION_NONCE>`:

```bash
vault operator rekey -target=recovery -verify -nonce="<VERIFICATION_NONCE>"
```

- [ ] The number of new shares required equals the new threshold (3 in the
      example).
- [ ] If verification is not completed, the old recovery keys remain valid and
      the ceremony can be cancelled (see step 6).
- [ ] Confirm Vault reports the rekey as complete and prints the new
      `Key N` verification values or success message.

## 5. Confirm completion and handle the backup

- [ ] Re-run `vault operator rekey -target=recovery -status`; no operation
      should remain in progress.
- [ ] Confirm `vault read sys/seal-status` still shows the expected `n` / `t`
      recovery share configuration and the cluster is unsealed.
- [ ] If `-backup` was used, the PGP-encrypted backup of the new shares can be
      retrieved once and then deleted:

  ```bash
  vault operator rekey -target=recovery -backup-retrieve
  vault operator rekey -target=recovery -backup-delete
  ```

  The backup endpoint is restricted; only the ceremony root/operator runs it.
  Delete it as soon as the new shares are safely stored with their holders.

## 6. Abort / rollback

- [ ] Any operator with sudo on the recovery rekey endpoints can cancel an
      in-progress ceremony:

  ```bash
  vault operator rekey -target=recovery -cancel
  ```

- [ ] Cancelling discards submitted old shares; old recovery keys remain the
      active set. If verification was enabled, cancelling verification
      likewise leaves old keys in force.
- [ ] Never leave a partially completed `-verify` operation in progress past
      the change window: the old keys remain valid but the cluster records the
      pending rekey.

## 7. After the ceremony

- [ ] Holders of old recovery keys destroy or archive them according to
      policy; confirm the old shares no longer reconstruct the recovery key by
      attempting `vault operator generate-root -init` (then cancel) only if
      policy requires proof.
- [ ] Update the custody record with new holder names and share indices
      (never the share values).
- [ ] If this ceremony was paired with an HSM key rotation, run the rewrap so
      seal-wrapped entries move to the new HSM key wrapper, then confirm
      `vault read sys/sealwrap/rewrap` shows `is_running = false` and
      `entries.failed = 0`.
- [ ] Close the ticket with the snapshot checksum, timestamps, operators, and
      confirmation that the backup was deleted.
