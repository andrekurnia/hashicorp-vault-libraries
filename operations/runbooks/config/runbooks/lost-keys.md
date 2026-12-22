# Runbook: lost unseal shares, recovery keys or root token

Severity guide: **SEV1** if a sealed cluster has fewer than the threshold of unseal shares
available; **SEV2** for a lost root token on an unsealed cluster, or fewer shares than desired but
still at or above threshold; **SEV3** for a lost share when threshold is comfortably met.

Placeholders only: `<UNSEAL_KEY>`, `<RECOVERY_KEY>`, `<OTP>`, `<ENCODED_TOKEN>`, `<NONCE>`,
`<VAULT_ADDR>`. Never store share values, recovery keys or tokens in tickets, chat, code or shell
history. Use the interactive prompts where possible.

## Triggers

- Fewer than the threshold of unseal key holders are available (departure, lost media, lost
  password manager).
- The root token is lost, revoked or unknown while emergency access is needed.
- Auto-unseal recovery keys are lost or suspected exposed.
- A share or recovery key is suspected compromised (treat as a rekey trigger, not just a loss).

## Diagnosis

Determine the seal type and thresholds first. `sys/seal-status` is readable without a token:

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
vault read sys/seal-status | grep -E '"(type|n|t|sealed|initialized)"'
```

- `type = "shamir"`: `n` shares exist, `t` are needed to unseal or to authorise privileged
  recovery operations. Count the shares you actually hold (distinct holders) against `t`.
- Admin/KMS seal type (auto-unseal): `sys/seal-status` reports the KMS seal type. Unsealing is done
  by the KMS, not by keys; recovery keys authorise root-token generation and recovery-key rekey,
  and `vault operator unseal -migrate` uses them during seal migration.

Then classify the situation:

| Available material | What is possible |
| --- | --- |
| Root token lost, cluster unsealed, at least `t` unseal shares (or recovery keys for auto-unseal) | Regenerate a root token with `vault operator generate-root` |
| At least `t` unseal shares, fewer shares than desired | Unseal is still possible; use `vault operator rekey` to issue a new share set and invalidate the old one |
| Fewer than `t` unseal shares on a sealed Shamir cluster | The cluster cannot be unsealed or rekeyed — there is no bypass. Recover by restoring a snapshot into a new cluster with new keys ([`storage-corruption.md`](storage-corruption.md)); without a snapshot the data is unrecoverable |
| Auto-unseal recovery keys lost but KMS works | The cluster still auto-unseals. Recovery operations need the threshold of recovery keys; protect the root token and KMS access, and treat root-token loss as unrecoverable unless a root token exists |
| Auto-unseal recovery keys compromised | Replace them with `vault operator rekey -target=recovery-key` |
| Any share or recovery key suspected exposed | Rekey immediately; compromised shares are invalidated when the rekey completes |

## Decision points

- **Can the cluster be unsealed right now?** If yes, secure access first (regenerate a root token
  if needed), then decide on rekey.
- **Regenerate root vs rekey:** losing a root token needs `generate-root`; losing or exposing share
  material needs `rekey`. Both require the current threshold (unseal shares for Shamir, recovery
  keys for auto-unseal).
- **Seal migration in progress?** Stop and escalate — do not mix `-migrate` with recovery attempts.
- **Was the loss malicious?** If shares may be in unauthorised hands, treat it as
  [`token-compromise.md`](token-compromise.md) as well: preserve audit logs and rotate everything
  the cluster protects.

## Mitigation

### Regenerate a root token (`vault operator generate-root`)

Run against the active node. The command uses a one-time password and needs `t` unseal keys
(Shamir) or `t` recovery keys (auto-unseal), entered by their holders:

```bash
vault operator generate-root -init
# Output gives an OTP (<OTP>) and a Nonce (<NONCE>).

# Each holder (needs at least t distinct holders) supplies a key:
vault operator generate-root -progress
# or non-interactively: vault operator generate-root -nonce="<NONCE>"

# When the threshold is reached Vault returns an encoded token (<ENCODED_TOKEN>).
vault operator generate-root -decode="<ENCODED_TOKEN>" -otp="<OTP>"
```

- The decoded value is a new **root token**. Store it directly in the break-glass vault and never
  in shell history or chat.
- Revoke the new root token when the emergency task is finished:
  `vault token revoke "<ROOT_TOKEN>"`.
- Using `-init` again cancels a pending generation.

### Reissue unseal shares (`vault operator rekey`)

Use when at least `t` current shares are still available (Shamir):

```bash
vault operator rekey -key-shares=5 -key-threshold=3
```

- The command prompts for the existing unseal keys (needs `t` of them) and then prints the new
  shares. Distribute the new shares to distinct holders immediately; the old shares stop working
  once the rekey completes.
- To split the ceremony across holders, start with `vault operator rekey -init -key-shares=5
  -key-threshold=3`, share the printed nonce, and have each holder run
  `vault operator rekey -nonce="<NONCE>"` with their existing key.

For auto-unseal recovery keys:

```bash
vault operator rekey -target=recovery-key -key-shares=5 -key-threshold=3
```

- Prompts for the threshold of existing recovery keys and prints the new recovery keys.
- Use this both when recovery keys are lost-but-above-threshold and when they are compromised.

Seal migration (out of scope here, mentioned for completeness): `vault operator unseal -migrate`
submits recovery keys when unsealing during a seal migration; follow
[`../../../auto-unseal/README.md`](../../../auto-unseal/README.md) and test the procedure before
relying on it.

### Losing fewer than `t` shares on a sealed cluster

There is no recovery mechanism inside Vault. Options, in order of preference:

1. Restore the newest snapshot into a new cluster (new initialization, new unseal shares) — see
   [`storage-corruption.md`](storage-corruption.md).
2. If no snapshot exists, the data encrypted under the lost threshold is unrecoverable. Rebuild
   the cluster and rotate every secret the old cluster held.

## Verification

```bash
vault read sys/seal-status | grep -E '"(n|t|sealed|type)"'   # n/t match the new policy after a rekey
vault token lookup                                            # after generate-root: shows the root policy
vault operator unseal                                         # optional: confirm new shares work at the next unseal
```

- After `generate-root`: the new token works for one administrative action and is then revoked;
  `vault token lookup "<ROOT_TOKEN>"` fails after revocation.
- After `rekey`: `sys/seal-status` shows the new `n`/`t`. Test that new shares are accepted at the
  next planned restart; old shares must be rejected.
- After `rekey -target=recovery-key`: the new recovery keys can authorise a test `generate-root`
  ceremony; old recovery keys are rejected.

## Communication and evidence

- Record the ceremony: date, seal type, who witnessed, which share numbers were used (never the
  values), and the outcome.
- Document the loss: what was lost, when it was noticed, which holders are unavailable, and the
  decision taken.
- Update the emergency-contact and share-custodian register; schedule rekey if the share set is
  now below the intended redundancy.
- For a compromised share: preserve audit logs and open an incident ticket linking to
  [`token-compromise.md`](token-compromise.md).
