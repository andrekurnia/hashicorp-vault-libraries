# Rekey and root token rotation — rotate unseal/recovery keys and the storage key, and replace root tokens

Edition: Vault OSS (no Enterprise features required)

Minimum Vault version: 1.15 (all commands and API fields shown exist in 1.15+)

This topic covers the three key ceremonies an operator runs against an unsealed Vault cluster:

| Command | What it changes | Authorized by | Downtime |
| --- | --- | --- | --- |
| `vault operator rekey` | Splits the root key into a new set of unseal shares (or recovery keys with `-target=recovery`) | Threshold of **current** unseal keys (or recovery keys) | None |
| `vault operator generate-root` | Mints a new root token | Threshold of current unseal keys (or recovery keys) + one-time OTP | None |
| `vault operator rotate` | Adds a new storage encryption key to the key ring | Token with `update` + `sudo` on `sys/rotate` | None |

Two read-only companions tell you where you stand: `vault operator key-status` (current
encryption key term, install time, estimated encryptions) and `vault read sys/rotate/config`
(automatic rotation interval, operation ceiling, enabled flag).

## What it is

- **Rekey** generates a fresh set of key shares for the root key. The number of shares and the
  threshold can change in the same operation (`-key-shares`, `-key-threshold`; defaults 5 and 3).
  The root key itself does not change — it is re-split, and the old shares stop working once the
  ceremony completes.
- **generate-root** creates a new root token from a quorum of key shares when the existing root
  token is lost, or when policy requires a fresh one. The new root token is delivered XORed
  with a one-time password (or encrypted to a PGP key) so it never appears in Vault's responses
  in the clear.
- **Storage key rotation** installs a new key in Vault's key ring. New writes are encrypted with
  the newest key; older keys remain in the ring to decrypt older data. Since Vault 1.7 this
  happens automatically before 2^32 encryption operations with one key; `sys/rotate/config` adds
  a time-based interval and a lower operation ceiling.
- On an **auto-unseal** cluster there are no unseal keys. `vault operator rekey -target=recovery`
  rotates the recovery keys, and recovery keys authorize `generate-root` and barrier rekeying.

## When to use it / When NOT to use it

Use it when:

- A share holder leaves the team, a share is suspected exposed, or you need a different
  threshold (for example 3-of-5 instead of 2-of-3).
- Your rotation policy's interval for unseal or recovery shares has elapsed.
- The root token is lost, or a root token may have leaked and must be replaced and revoked.
- You want to rotate the storage encryption key on a schedule or after a suspected storage
  exposure, or configure the automatic rotation interval.

Do **not** use it when:

- You need to rotate TLS certificates for the listener or Raft cluster — use the rolling reload
  procedure in [`../raft-ha/rotate-revoke.md`](../raft-ha/rotate-revoke.md).
- You are changing the seal type (Shamir to cloud KMS auto-unseal or back) — that is a seal
  migration, not a rekey; see [`../auto-unseal/README.md`](../auto-unseal/README.md).
- You want to rotate application secrets or dynamic credentials. Rekey never touches stored
  data; rotate credentials through their secret engine and revoke existing leases
  (`vault lease revoke`).
- You still hold a working root token and simply want a different token: create a new token
  with the needed policies and revoke the old root — `generate-root` is for when you cannot use
  the existing root.
- You expect `vault operator rotate` to re-encrypt every existing value immediately. It only
  adds a key; old data stays readable through older keys in the key ring.

## How it works

**Rekey protocol.** `vault operator rekey -init` starts one attempt at a time and returns a
`Nonce`. Each holder then submits a current key share with the same nonce
(`vault operator rekey -nonce="<NONCE>"`). When `threshold` valid shares have been collected,
Vault generates the new share set and returns the new shares. The call completes only when
`required` (the old threshold) is met; progress is visible with `-status`.
`-cancel` discards the attempt. With `-backup` (PGP keys only), Vault stores the
PGP-encrypted new shares in core storage so a failed distribution can be recovered with
`-backup-retrieve`, then removed with `-backup-delete`.

**Verification round.** With `-init ... -verify`, phase one returns the new shares and a
`Verification Nonce` but does **not** commit them. Only when `threshold` of the **new** shares
are submitted (`vault operator rekey -verify -nonce="<VERIFICATION_NONCE>"`) does Vault commit
and invalidate the old shares. Cancelling during verification (`-cancel`) leaves the current
shares valid, which is why `-verify` is the safe choice for production rotation.

**PGP-encrypted output.** `-pgp-keys="<KEY_FILE_1>,..."` (or `keybase:<user>`) encrypts each new
share to one recipient, in order; Vault returns ciphertext only, so plaintext shares never
cross the network or terminal.

**API endpoints.** `POST/GET/DELETE /sys/rekey/init`, `POST /sys/rekey/update`,
`GET/POST/DELETE /sys/rekey/verify`, `GET/DELETE /sys/rekey/backup`. Recovery keys use the same
shape under `/sys/rekey-recovery-key/init`, `/update`, `/verify`, `/backup`. These endpoints are
authorized by the key shares themselves and are not root-protected; Vault does not require
`sudo` on them. Their unseal-key submissions are on Vault's audit exemption list, so shares are
never written to audit devices.

**generate-root.** `vault operator generate-root -init` starts an attempt and prints a `Nonce`,
an `OTP` (or pass `-otp`/`-generate-otp`, or encrypt the result to a PGP key with `-pgp-key`)
and progress counters. Holders submit current unseal keys with the nonce (recovery keys on
auto-unseal clusters). When the threshold is reached Vault prints an `Encoded Token`;
`vault operator generate-root -decode="<ENCODED_TOKEN>" -otp="<OTP>"` reveals the new root
token. `-status` shows progress and `-cancel` resets the attempt. API:
`POST /sys/generate-root/init`, `POST /sys/generate-root/update`,
`GET/DELETE /sys/generate-root/attempt`. The resulting root token is a normal root token: use
it for the immediate task and revoke it, and revoke the previous root token once the new one is
confirmed working.

**Storage key rotation and policy.** `vault operator rotate` calls `POST /sys/rotate`, which is
root-protected: a policy needs `update` **and** `sudo`. `vault operator key-status` reads
`GET /sys/key-status` (`term`, `install_time`, `encryptions`; the encryption estimate is only
accurate when queried on the active node). `GET/POST /sys/rotate/config` reads or writes the
automatic rotation policy (`interval`, `max_operations`, `enabled`) without `sudo`: `interval`
is a duration with a minimum of `24h`; `max_operations` has a minimum of `1000000`; setting
`enabled=false` pauses automatic rotation. [`policies/rekey-operator.hcl`](policies/rekey-operator.hcl)
grants exactly these paths.

## Prerequisites

- Vault 1.15 or later, initialized and **unsealed**, with the active node reachable at
  `VAULT_ADDR`.
- A quorum of current key holders available for the ceremony. For 5 shares / threshold 3, three
  of the five holders must each submit a share (recovery keys on auto-unseal clusters).
- `vault` CLI on the operator workstation.
- If shares will be distributed remotely: one PGP key pair per holder, public keys on the
  operator's machine (`gpg --armor --export "<HOLDER_EMAIL>" > holder-N.asc`).
- An encrypted snapshot taken before the ceremony, and a note of which share set unseals it
  (pre-rekey snapshots need the old shares).
- A token with the rekey-operator policy for `sys/rotate`, `sys/rotate/config`, `sys/key-status`
  and the rekey status endpoints, and an operator or root token for creating/deleting that
  policy and revoking tokens. See [`policies/rekey-operator.hcl`](policies/rekey-operator.hcl).
- A change record listing the new holders, share count, threshold and where the new shares are
  stored (offline escrow or password manager, never beside a snapshot).

## Step-by-step walkthrough

Run everything against the active node. Steps 1–2 are preparation; 3–6 are the ceremonies.

### 1. Pre-flight

```bash
export VAULT_ADDR="https://<ACTIVE_NODE_HOSTNAME>:8200"
export VAULT_TOKEN="<ROOT_OR_ADMIN_TOKEN>"

vault status                              # Initialized true, Sealed false
vault operator key-status                 # record term and install_time
vault operator raft list-peers            # HA clusters: note the active peer

# Encrypted snapshot first; a pre-rekey snapshot is unsealed with the OLD shares.
VAULT_CLIENT_TIMEOUT=10m vault operator raft snapshot save /var/backups/vault/pre-rekey.snap
```

### 2. Create the rekey-operator token (then stop using root for the ceremony)

```bash
vault policy write rekey-operator policies/rekey-operator.hcl

umask 077
vault token create -policy=rekey-operator -ttl=30m -max-ttl=2h \
  -display-name=rekey-ops -field=token > /tmp/rekey-ops-token

# Retire the administrative token from your shell now; only re-use it for policy cleanup.
unset VAULT_TOKEN
```

### 3. Rotate the storage encryption key

```bash
export VAULT_TOKEN="$(cat /tmp/rekey-ops-token)"

vault read sys/rotate/config
vault write sys/rotate/config @config/rotate-config.json
vault read sys/rotate/config               # interval 2160h, max_operations 1000000000, enabled true

vault operator rotate                      # installs the new key; prints Key Term
vault operator key-status                  # Key Term incremented, Install Time updated
```

### 4. Rotate unseal keys with verification (Shamir clusters)

```bash
# 4a. Initialize. Prints Nonce and Verification Required: true. Record <NONCE>.
vault operator rekey -init -key-shares=5 -key-threshold=3 -verify

# 4b. Three current holders submit their shares (stdin keeps keys out of shell history).
echo "<UNSEAL_KEY_1>" | vault operator rekey -nonce="<NONCE>" -
echo "<UNSEAL_KEY_2>" | vault operator rekey -nonce="<NONCE>" -
echo "<UNSEAL_KEY_3>" | vault operator rekey -nonce="<NONCE>" -
```

The final submission prints `Complete true`, the five new shares and a `Verification Nonce`
(`<VERIFICATION_NONCE>`). Have each new holder confirm they can read their share (decrypt if
PGP was used), then commit:

```bash
# 4c. Three holders of the NEW shares confirm the new set works.
echo "<NEW_UNSEAL_KEY_1>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -
echo "<NEW_UNSEAL_KEY_2>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -
echo "<NEW_UNSEAL_KEY_3>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -

vault operator rekey -status               # no attempt in progress
```

With PGP-encrypted distribution, replace the `-init` line with:

```bash
vault operator rekey -init -key-shares=5 -key-threshold=3 -verify \
  -pgp-keys="<PGP_KEY_FILE_1>,<PGP_KEY_FILE_2>,<PGP_KEY_FILE_3>,<PGP_KEY_FILE_4>,<PGP_KEY_FILE_5>"
```

Vault returns PGP-encrypted shares; each holder decrypts theirs. If you also passed `-backup`,
retrieve the encrypted backup once for safety and delete the stored copy after distribution:
`vault operator rekey -backup-retrieve`, then `vault operator rekey -backup-delete`.

On an auto-unseal cluster (AWS KMS, Azure Key Vault, GCP Cloud KMS) rotate **recovery keys**
instead:

```bash
vault operator rekey -target=recovery -init -key-shares=5 -key-threshold=3 -verify
echo "<RECOVERY_KEY_1>" | vault operator rekey -target=recovery -nonce="<NONCE>" -
echo "<RECOVERY_KEY_2>" | vault operator rekey -target=recovery -nonce="<NONCE>" -
echo "<RECOVERY_KEY_3>" | vault operator rekey -target=recovery -nonce="<NONCE>" -
# Commit with three NEW recovery keys using: vault operator rekey -target=recovery -verify -nonce="<VERIFICATION_NONCE>"
```

### 5. Replace the root token with generate-root

Use the **current** unseal keys — after step 4 that is the new set. These endpoints are
authorized by the shares, so no token is needed; `unset VAULT_TOKEN` makes that explicit.

```bash
unset VAULT_TOKEN

# 5a. Start. Prints Nonce, Progress 0/3 and a one-time OTP. Record <NONCE> and <OTP>.
vault operator generate-root -init

# 5b. Three holders submit current unseal keys (recovery keys on auto-unseal clusters).
echo "<NEW_UNSEAL_KEY_1>" | vault operator generate-root -nonce="<NONCE>" -
echo "<NEW_UNSEAL_KEY_2>" | vault operator generate-root -nonce="<NONCE>" -
echo "<NEW_UNSEAL_KEY_3>" | vault operator generate-root -nonce="<NONCE>" -
# After the third: Complete true, Progress 3/3, Encoded Token: <ENCODED_TOKEN>

# 5c. Decode to obtain the new root token. Do not paste it into tickets or chat.
vault operator generate-root -decode="<ENCODED_TOKEN>" -otp="<OTP>"
```

Create what you need with the new root token, then revoke both the old and the new root token:

```bash
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token create -policy=rekey-operator -ttl=30m -max-ttl=2h \
  -display-name=rekey-ops -field=token > /tmp/rekey-ops-token
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token revoke "<OLD_ROOT_TOKEN>"
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token revoke -self
```

### 6. Close the rotation window

```bash
export VAULT_TOKEN="$(cat /tmp/rekey-ops-token)"
bash verify.sh                             # read-only checks plus capability probes

vault token revoke -self                   # operator token revokes itself
rm -f /tmp/rekey-ops-token
```

Keep the policy for future windows, or delete it with an admin token:
`vault policy delete rekey-operator`.

## Verification

| Check | Command | Expected |
| --- | --- | --- |
| Node unsealed after ceremonies | `vault status` | `Sealed: false`, same cluster unchanged |
| Storage key rotated | `vault operator key-status` | `term` incremented; `install_time` updated |
| Automatic rotation policy | `vault read sys/rotate/config` | `interval` `2160h`, `max_operations` `1000000000`, `enabled` `true` |
| No rekey pending | `vault operator rekey -status` | no rekey operation in progress |
| Old root token dead | `vault token lookup "<OLD_ROOT_TOKEN>"` | `Code: 403` / permission denied |
| New root token usable (before self-revoke) | `VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token lookup` | policies include `root`, type `service` |
| Operator token boundaries | `bash verify.sh` capability probes | `sys/rotate -> update, sudo`; `sys/rotate/config -> read, update`; `sys/generate-root/init -> deny` |
| New shares reconstruct the key | Unseal one standby in a maintenance window with three new shares | Node returns to `Sealed: false` |

## Rotation and revocation

- **Cadence.** Rotate unseal or recovery shares at least annually and on any holder change or
  suspicion; rotate the storage encryption key on a fixed interval via `sys/rotate/config`
  (for example `2160h` = 90 days); issue root tokens only as break-glass and revoke them after
  use; operator tokens live for one window (`30m`, max `2h`).
- **Old material.** Destroy superseded shares after the new set is verified, except the
  previous set kept only as long as pre-rekey snapshots are in retention. Old root and operator
  tokens are revoked, never left to expire alone.
- **Abort.** `vault operator rekey -cancel` and `vault operator generate-root -cancel` reset
  in-flight ceremonies; cancelling a rekey during verification leaves the current shares valid.
- **Incident.** Leaked share: rekey with `-verify` immediately. Leaked root: `generate-root`,
  revoke the old root, then revoke tokens and dynamic leases from the exposure window
  (`vault token revoke -accessor`, `vault lease revoke -prefix`). Lost quorum: restore a
  snapshot into a freshly initialized cluster with a new key set
  ([`../snapshot-restore/README.md`](../snapshot-restore/README.md)).
- Full procedures, emergency playbooks and cleanup: [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `rekey already in progress` on `-init` | An earlier attempt was started and not cancelled | `vault operator rekey -status`, then `vault operator rekey -cancel` and re-init |
| Rekey progress stops below the threshold | Wrong or stale share submitted; shares from different generations | Use the current share set; old shares are invalid once a rekey or its verification commits. Cancel and restart if parameters must change |
| New shares lost before verification completes | Phase two cannot reach the new threshold | `vault operator rekey -cancel` — the current shares remain valid; start over |
| `permission denied` on `vault operator rotate` | Token lacks `update` or `sudo` on `sys/rotate` | Use the rekey-operator policy (both capabilities are required) or an admin token |
| `permission denied` on `vault write sys/rotate/config` | Token lacks `update` on `sys/rotate/config` | Grant `read`/`update` on `sys/rotate/config` — no `sudo` needed |
| `vault write sys/rotate/config` rejected for interval or operations | `interval` below `24h` or `max_operations` below `1000000` | Use a duration such as `24h` or larger and a value of at least `1000000` |
| Rekey or generate-root fails with "Vault is sealed" | Node is sealed | Unseal the cluster with current shares first |
| generate-root decode fails or prints nothing | Wrong OTP, or encoded token mistyped | Re-check `<OTP>` from `-init`; restart with `vault operator generate-root -cancel` and a new attempt |
| generate-root progress resets or says none in progress | Attempt cancelled or completed | `vault operator generate-root -status`; start a new `-init` |
| `encryptions` in key-status looks low or uneven | The estimate is only cluster-wide when read on the active node | Query the active node; this does not affect rotation |
| Auto-unseal cluster: recovery keys look unchanged after a plain rekey | Plain rekey targets the barrier/root key; recovery keys are rotated only with `-target=recovery` | Use `vault operator rekey -target=recovery ...` to rotate recovery keys |
| Unseal fails after a rekey | Old shares were used, or fewer than threshold new shares | Use three of the five new shares; old shares no longer reconstruct the root key |

## Security notes

- **Split trust.** Never let one person hold `threshold` shares. For 3-of-5, five custodians
  hold one share each; the operator who runs the ceremony should be a sixth person or at least
  not hold a share. Record holders and share numbers in the change ticket, never the shares.
- **Ceremony hygiene.** Submit shares via prompt or stdin (`... -`), not as command-line
  arguments that land in shell history and process listings. Do not copy shares into chat,
  tickets, email or the same directory as snapshots.
- **Prefer `-verify`.** It proves the new shares are readable and usable before old shares are
  invalidated. Combine with `-pgp-keys` so shares are encrypted to each holder and plaintext
  never exists on the operator host; if you use `-backup`, remember to run `-backup-delete`
  after distribution.
- **Snapshots contain the key ring and the token store.** Treat every snapshot as sensitive as
  the cluster itself. A snapshot taken before a rekey still needs the old shares to unseal, and
  a leaked snapshot lets its holder read the data it contains: rotate the root token, revoke
  operator tokens and leases issued since the snapshot, and rekey
  ([`../snapshot-restore/rotate-revoke.md`](../snapshot-restore/rotate-revoke.md)).
- **Least privilege.** [`policies/rekey-operator.hcl`](policies/rekey-operator.hcl) grants only
  key-status, rekey, recovery-rekey, rotate and rotate-config paths. `sudo` appears only on
  `sys/rotate`, as Vault requires for that root-protected endpoint; ceremony endpoints stay
  share-authorized. The policy is for short-lived tokens (`30m`, max `2h`), not applications.
- **Root tokens are break-glass.** Use `generate-root` output immediately, create the narrow
  operator tokens you need, then revoke both the new and the old root token. Never store root
  tokens in CI, apps or config files.
- **Audit.** The share-submission endpoints are audit-exempt by design; record the ceremony in
  your change system instead. Confirm via [`../audit/README.md`](../audit/README.md) that
  `sys/rotate` and `sys/rotate/config` calls are being logged.
- **After compromise.** Rotate keys, then revoke tokens and leases issued in the exposure
  window, and review audit logs for the affected accessors.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Policy: [`policies/rekey-operator.hcl`](policies/rekey-operator.hcl)
- Config: [`config/rekey-init.json`](config/rekey-init.json),
  [`config/rotate-config.json`](config/rotate-config.json),
  [`config/local-lab/node.hcl`](config/local-lab/node.hcl)
- Verification: [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling operations topics: [auto-unseal](../auto-unseal/README.md) ·
  [snapshot and restore](../snapshot-restore/README.md) · [Raft HA](../raft-ha/README.md) ·
  [audit devices](../audit/README.md) · [hardening](../hardening/README.md) ·
  [incident runbooks](../runbooks/README.md)
- Background: [`vault-core`](../../vault-core/README.md)
- Use cases: [C1.13 rotate the root token](../../use-cases/common/C1.13-rotate-root-token.md) ·
  [C1.12 Raft snapshot and restore](../../use-cases/common/C1.12-raft-snapshot-and-restore.md) ·
  [M1.13 auto-unseal with cloud KMS](../../use-cases/mid/M1.13-auto-unseal-cloud-kms.md)
- **Vault Enterprise:** [HSM auto-unseal](../enterprise/seal-wrap/README.md)
