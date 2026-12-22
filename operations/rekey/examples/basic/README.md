# rekey / root-token rotation — basic walkthrough

This walkthrough runs against a **local single-node Raft server started as a normal Vault
process** (`vault server -config=...`), not a dev server: `vault server -dev` is an in-memory,
local development only server with a single auto-unsealed key, so it has no unseal-key quorum
to rekey or to generate a root token from. Everything here lives under `/tmp/vault-rekey-lab`
and is deleted at the end. Never use real keys or tokens in a lab.

Run steps 1 and 2 in two terminals from this folder (`operations/rekey/examples/basic`).

## 1. Start the lab server (terminal 1)

```bash
vault server -config=../../config/local-lab/node.hcl
```

Leave it running. Logs stay in this terminal.

## 2. Initialize, unseal and create an operator token (terminal 2)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"

# One-time initialization: 5 unseal shares, any 3 required. Vault prints the shares and the
# initial root token ONCE. In this lab they are displayed on screen; in production they are
# captured by the holders (typically PGP-encrypted) and never shown in a shared terminal.
vault operator init -key-shares=5 -key-threshold=3
```

Copy the printed values into your notes as `<UNSEAL_KEY_1>` ... `<UNSEAL_KEY_5>` and
`<OLD_ROOT_TOKEN>`, then unseal and create the operator token:

```bash
# Three of the five shares unseal the node (order does not matter).
vault operator unseal "<UNSEAL_KEY_1>"
vault operator unseal "<UNSEAL_KEY_2>"
vault operator unseal "<UNSEAL_KEY_3>"
vault status                     # Sealed: false

# Least-privilege policy for the rotation window, then a short-lived operator token.
export VAULT_TOKEN="<OLD_ROOT_TOKEN>"
vault policy write rekey-operator ../../policies/rekey-operator.hcl
umask 077
vault token create -policy=rekey-operator -ttl=30m -max-ttl=2h \
  -display-name=rekey-ops -field=token > /tmp/rekey-ops-token
```

## 3. Rotate the storage encryption key (online, no quorum)

```bash
export VAULT_TOKEN="$(cat /tmp/rekey-ops-token)"

# Before: key term and automatic rotation policy.
vault operator key-status
vault read sys/rotate/config

# Tighten automatic rotation to a 90-day interval with an explicit operation ceiling.
vault write sys/rotate/config @../../config/rotate-config.json
vault read sys/rotate/config

# Install a new storage encryption key in the key ring now.
vault operator rotate
vault operator key-status          # Key Term is now 2; install_time updated
```

The operator token is allowed `update` on `sys/rotate` (with `sudo`, because the endpoint is
root-protected) and `update` on `sys/rotate/config`. Confirm with capability checks:

```bash
vault token capabilities sys/rotate            # update, sudo
vault token capabilities sys/rotate/config     # read, update
```

## 4. Rotate the unseal keys with a verification round

The rekey is driven by the operator token plus three current unseal shares. `-verify` makes
Vault hand out the new shares first and commit the change only after three of the **new**
shares are submitted, so the rotation cannot leave you with a lost share set.

```bash
export VAULT_TOKEN="$(cat /tmp/rekey-ops-token)"

# 4a. Start the rekey. Prints Nonce, Started true, Key Shares 5, Key Threshold 3,
#     Verification Required true. Copy the Nonce as <NONCE>.
vault operator rekey -init -key-shares=5 -key-threshold=3 -verify

# 4b. Three current holders each submit their share (pipe the key on stdin; never type it
#     into a shell command that is logged). Prompts appear only when run interactively.
echo "<UNSEAL_KEY_1>" | vault operator rekey -nonce="<NONCE>" -
echo "<UNSEAL_KEY_2>" | vault operator rekey -nonce="<NONCE>" -
echo "<UNSEAL_KEY_3>" | vault operator rekey -nonce="<NONCE>" -
```

The third submission completes phase one: Vault prints `Complete true`, the five **new** unseal
shares (`Keys` / `keys_base64`), `Verification Required true` and a `Verification Nonce`
(`<VERIFICATION_NONCE>`). These new shares are not active yet. Record them as
`<NEW_UNSEAL_KEY_1>` ... `<NEW_UNSEAL_KEY_5>` and commit them:

```bash
# 4c. Three holders of the NEW shares confirm they can reconstruct the key.
echo "<NEW_UNSEAL_KEY_1>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -
echo "<NEW_UNSEAL_KEY_2>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -
echo "<NEW_UNSEAL_KEY_3>" | vault operator rekey -verify -nonce="<VERIFICATION_NONCE>" -

# 4d. The operation is finished and the old shares no longer reconstruct the root key.
vault operator rekey -status
```

If you had lost the new shares before step 4c, `vault operator rekey -cancel` would discard
the pending rekey and leave the **current** shares valid. Once 4c completes, only the new
shares work: any future unseal, rekey or generate-root uses `<NEW_UNSEAL_KEY_*>`.

## 5. Rotate the root token with generate-root

A quorum of **current** unseal keys (the new ones from step 4) authorizes a fresh root token.
The endpoints are unauthenticated by design, so drop the operator token for this ceremony:

```bash
unset VAULT_TOKEN

# 5a. Start the attempt. Prints Nonce, Progress 0/3, Complete false, and a one-time OTP.
#     Save them as <NONCE> and <OTP>; the OTP decrypts the encoded token.
vault operator generate-root -init

# 5b. Three holders submit the current unseal keys.
echo "<NEW_UNSEAL_KEY_1>" | vault operator generate-root -nonce="<NONCE>" -
echo "<NEW_UNSEAL_KEY_2>" | vault operator generate-root -nonce="<NONCE>" -
echo "<NEW_UNSEAL_KEY_3>" | vault operator generate-root -nonce="<NONCE>" -
```

The third submission prints `Complete true`, `Progress 3/3` and `Encoded Token`. Decode it:

```bash
# 5c. With the OTP from 5a, decode the root token. This prints the new root token.
vault operator generate-root -decode="<ENCODED_TOKEN>" -otp="<OTP>"
```

Copy the printed value as `<NEW_ROOT_TOKEN>`, then swap root tokens and retire the old one:

```bash
# 5d. The new token works and is a root token.
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token lookup | grep -E 'policies|ttl|type'

# 5e. Revoke the old root token using the new one.
VAULT_TOKEN="<NEW_ROOT_TOKEN>" vault token revoke "<OLD_ROOT_TOKEN>"

# 5f. The old root token is dead.
VAULT_TOKEN="<OLD_ROOT_TOKEN>" vault token lookup        # Code: 403, permission denied
```

In production, use the new root token only to create the specific operator tokens or policy
changes you need, then revoke it too (`vault token revoke -self`).

## 6. Verify and check capabilities

```bash
export VAULT_TOKEN="$(cat /tmp/rekey-ops-token)"
bash ../../verify.sh
```

Expected highlights:

- `[OK] key ring status readable` — `term` shows the rotated key (2 in this lab).
- `[OK] automatic key rotation policy readable` — `interval` `2160h`, `max_operations`
  `1000000000`, `enabled` `true`.
- Capability probes: `sys/rotate -> update, sudo`, `sys/rotate/config -> read, update`,
  `sys/rekey/init -> read, update, delete`, `sys/generate-root/init -> deny` (that endpoint is
  authorized by key shares, not by policy).

## 7. Rotate, revoke and tear down

Revoke the operator token with its own value, stop the lab, and remove its state:

```bash
vault token revoke -self
unset VAULT_ADDR VAULT_TOKEN
rm -f /tmp/rekey-ops-token
```

Press `Ctrl+C` in terminal 1 to stop the lab server, then delete its data directory (the
rotated key ring and all lab state live there):

```bash
rm -rf /tmp/vault-rekey-lab
```

For emergency procedures, scheduled rotation policy, recovery-key rotation on auto-unseal
clusters, PGP-encrypted share distribution and token/lease revocation, see
[`../../rotate-revoke.md`](../../rotate-revoke.md).

## What just happened

- **Storage encryption key rotation** (`vault operator rotate`) installed a new key in the
  key ring: new writes use term 2, old data is still decrypted with term 1. No unseal keys were
  involved, only the operator token with `update` + `sudo` on `sys/rotate`.
- **Rekey with verification** replaced the five unseal shares (threshold three) without
  downtime. The root key itself did not change; it was re-split, and the verification round
  proved three new shares could reconstruct it before the old shares were invalidated.
- **generate-root** combined three of those current unseal shares with a one-time OTP to mint a
  new root token, which was then used to revoke the old root token.
- The **rekey-operator policy** granted only the key-rotation endpoints, with `sudo` on the one
  root-protected endpoint (`sys/rotate`); ceremony endpoints stayed share-authorized.
