# Seal wrap and HSM rekey ceremony — basic runbook (Vault Enterprise)

**Vault Enterprise** — requires a valid Vault Enterprise Plus (HSM) license and a
reachable PKCS#11 HSM. This is a **ceremony runbook**, not a dev-server demo:
seal wrapping, PKCS#11 auto-unseal, and recovery keys cannot be exercised on a
`vault server -dev` server (it runs an in-memory, local development only Shamir
seal with no HSM). Nothing here has been run against a live cluster; every
command is a template taken from the official Vault Enterprise documentation.
Replace every `<PLACEHOLDER>` and confirm the cluster, HSM state, and license
before executing any step.

Run the commands below from this `examples/basic/` directory unless a step says
otherwise, so the relative `config/` and `policies/` paths resolve.

## Prerequisites

- Vault Enterprise Plus (HSM) cluster, already initialized with `seal "pkcs11"`
  (see [`../../config/vault-pkcs11.hcl`](../../config/vault-pkcs11.hcl)). If the
  cluster is not yet HSM-sealed, stop here: initializing or migrating the seal
  is a separate, change-window procedure outside this runbook.
- PKCS#11 HSM slot/token with an AES key and an HMAC key that Vault can read.
- Root token or a token from [`../../policies/seal-wrap-operator.hcl`](../../policies/seal-wrap-operator.hcl)
  (and [`../../policies/rekey-operator.hcl`](../../policies/rekey-operator.hcl)
  for the ceremony) for the steps that need `sudo`.
- Two or more operators available for the recovery-key rekey ceremony (Step 9),
  plus [`../../config/rekey-ceremony-checklist.md`](../../config/rekey-ceremony-checklist.md)
  printed or open on a second screen.
- A recent Raft snapshot and confirmation from the HSM administrator that the
  HSM is healthy and no maintenance is scheduled.

## Step 1 — Set environment and confirm the Enterprise Plus entitlement

In terminal A:

```bash
export VAULT_ADDR="https://vault-hsm.example.com:8200"
export VAULT_CACERT="/etc/vault.d/tls/ca.crt"
export VAULT_TOKEN="<ROOT_TOKEN>"
```

(If you prefer not to put the token in the environment, run `vault login` and
paste the root token at the prompt; it is not echoed.)

```bash
vault read sys/license/status
vault version
```

Confirm the license includes HSM / seal wrap support (the license response lists
features; look for seal wrap / HSM entitlement) and note the exact Vault version
in the change ticket. If `sys/license/status` shows no seal wrap feature, stop:
the endpoint will not work.

## Step 2 — Pre-flight seal and HSM status (read-only)

```bash
vault status
vault read sys/seal-status
```

Confirm:

- `type` is `pkcs11` (or your auto-unseal type),
- `initialized = true` and `sealed = false`,
- `recovery_seal = true` — the cluster uses recovery keys, not unseal keys, for
  recovery operations.

`sys/seal-status` does **not** report per-mount seal wrapping. Mount wrapping is
checked in Step 5.

## Step 3 — (Optional) Create least-privilege operator tokens

Skip this step if you are using the root token for the change window. Otherwise
write the two policies and mint short-lived operator tokens. The first token can
inspect status and manage mounts with seal wrap; the second can only drive the
recovery-key rekey endpoints. Splitting them lets one operator hold the mount
token and a different pair of operators drive the ceremony.

```bash
vault policy write seal-wrap-operator ../../policies/seal-wrap-operator.hcl
vault policy write rekey-operator      ../../policies/rekey-operator.hcl
```

Mint tokens with an explicit TTL and save the token value somewhere safe; do not
paste it into tickets or logs:

```bash
umask 077
vault token create -policy=seal-wrap-operator -ttl=1h -orphan -format=json \
  | jq -r '.auth.client_token' > ./sealwrap-operator.token
vault token create -policy=rekey-operator -ttl=1h -orphan -format=json \
  | jq -r '.auth.client_token' > ./rekey-operator.token
```

Then, in a separate shell for the operator steps:

```bash
export VAULT_TOKEN="$(cat ./sealwrap-operator.token)"
```

Never print the file contents. Delete both token files once the change window
closes and revoke the tokens by accessor (see `../../rotate-revoke.md`).

## Step 4 — Mount a KV v2 engine with seal wrapping enabled

`seal_wrap` is a mount option set at mount time and **cannot be changed later**.
It lives inside the `options` map, whose values are strings, so the payload uses
`"seal_wrap": "true"` alongside `"version": "2"`:

```bash
cat ../../config/mount-sealwrap.json
```

```json
{
  "type": "kv",
  "description": "KV v2 mount with seal wrapping enabled (Vault Enterprise)",
  "options": {
    "version": "2",
    "seal_wrap": "true"
  },
  "config": {
    "default_lease_ttl": "1h",
    "max_lease_ttl": "24h"
  }
}
```

Create the mount through the HTTP API (the mounts endpoint is restricted and
requires a token with `sudo` on `sys/mounts/kv-sealed`, or the root token):

```bash
curl -sS \
  --header "X-Vault-Token: <ROOT_TOKEN>" \
  --request POST \
  --data @../../config/mount-sealwrap.json \
  "$VAULT_ADDR/v1/sys/mounts/kv-sealed"
```

The call returns `204 No Content` on success. Confirm the mount's `seal_wrap`
flag:

```bash
vault secrets list -detailed | awk 'NR==1 || /^kv-sealed\//'
```

The `Seal Wrap` column for `kv-sealed/` should read `true`. You can also inspect
the raw mount record:

```bash
vault read -format=json sys/mounts/kv-sealed | jq '.data.seal_wrap, .data.options'
```

Expect `seal_wrap` to be `true` and `options` to contain `"version": "2"` and
`"seal_wrap": "true"`.

## Step 5 — Write and read a test secret (no values printed)

Every wrapped write to this mount also reaches the HSM, and reads may be served
from the in-memory unwrapped cache (still barrier-encrypted at rest). Use a
placeholder value and print only key names:

```bash
vault kv put kv-sealed/demo app=payments value="<DEMO_SECRET_VALUE>"
vault kv get -format=json kv-sealed/demo | jq '.data.data | keys'
```

The data is still transparently encrypted by the barrier; the per-mount
`seal_wrap` option asks the KV plugin to also wrap the CSP fields it marks as
wrappable through the seal. If the write takes noticeably longer than a write
to a non-wrapped mount, that is expected HSM latency.

## Step 6 — Inspect rewrap status (read-only)

```bash
vault read sys/sealwrap/rewrap
```

Sample shape (values are counts, not secrets):

```json
{
  "entries": {
    "failed": 0,
    "processed": 30,
    "succeeded": 30
  },
  "is_running": false
}
```

- `is_running` is `false` when no background rewrap is active.
- The counters describe the most recent rewrap run.
- Reading this endpoint is restricted; the `seal-wrap-operator` policy includes
  `sudo` on exactly `sys/sealwrap/rewrap` for that reason.

Do not start a rewrap yet. The first time you need it is after an HSM key
rotation (Step 8) or a seal migration.

## Step 7 — HSM key rotation overview

Seal wrapping uses the HSM key named by `key_label` (AES) and `hmac_key_label`
(HMAC). Rotating those keys is an HSM-administrator action followed by a Vault
configuration change and a bulk rewrap. The full command sequence is in
[`../../rotate-revoke.md`](../../rotate-revoke.md); the short version:

1. HSM admin creates new AES and HMAC keys under new labels (for example
   `vault-hsm-key-2026a` and `vault-hsm-hmac-key-2026a`). Old keys stay active.
2. In [`../../config/vault-pkcs11.hcl`](../../config/vault-pkcs11.hcl), point
   `key_label`/`hmac_key_label` at the new labels and set
   `default_key_label`/`default_hmac_key_label` to the OLD labels so existing
   wrapped entries can still be decrypted.
3. Restart Vault nodes so they load the new seal configuration; confirm
   `vault status` and `vault read sys/seal-status`.
4. Start the rewrap and watch it finish:

```bash
vault write -f sys/sealwrap/rewrap
vault read -format=json sys/sealwrap/rewrap | jq '{is_running, entries}'
```

`POST /sys/sealwrap/rewrap` returns `202` when a rewrap starts (or `200` if one
is already running) and works in the background. Repeat the read until
`is_running` is `false` and `entries.failed` is `0` before retiring the old HSM
keys in the HSM.

## Step 8 — Recovery-key rekey ceremony

Follow [`../../config/rekey-ceremony-checklist.md`](../../config/rekey-ceremony-checklist.md)
step by step with the operators present. The command sequence, for reference:

1. Confirm no rekey is in progress:

   ```bash
   vault operator rekey -target=recovery -status
   ```

2. Initialize with dual control: 5 shares, threshold 3, PGP-encrypted shares,
   stored backup, and verification enabled:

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

   Record the returned `<NONCE>` and, because `-verify` was set,
   `<VERIFICATION_NONCE>` in the ceremony ticket.

3. Each holder of an existing recovery key enters one share when prompted (the
   CLI asks for `Key #N`). Repeat until 3 shares are accepted. The CLI reads
   shares interactively; never pass them on the command line or store them in
   shell history:

   ```bash
   vault operator rekey -target=recovery -nonce="<NONCE>"
   ```

4. Because verification is enabled, the recovery key is **not actually rotated**
   until the holders of the NEW shares re-enter the threshold of new shares
   against the verification nonce:

   ```bash
   vault operator rekey -target=recovery -verify -nonce="<VERIFICATION_NONCE>"
   ```

5. On success, retrieve (once, if needed) and then delete the PGP-encrypted
   backup of the new shares:

   ```bash
   vault operator rekey -target=recovery -backup-retrieve
   vault operator rekey -target=recovery -backup-delete
   ```

6. If anything goes wrong before verification completes, cancel and keep the
   old keys:

   ```bash
   vault operator rekey -target=recovery -cancel
   ```

7. Close out with read-only checks:

   ```bash
   vault operator rekey -target=recovery -status
   vault read sys/seal-status
   ```

Confirm the cluster is unsealed, `recovery_seal` is still `true`, and no rekey
operation remains in progress. Destroy the old shares according to policy and
update the custody record (holders and share indices only — never share values).

## Step 9 — Verify the cluster state

Run the read-only verification script from the topic root:

```bash
cd ../.. && bash verify.sh
```

[`../../verify.sh`](../../verify.sh) checks seal type, initialized/sealed state,
`recovery_seal`, per-mount `seal_wrap`, rewrap counters, license entitlement
hints, and capability probes. It never reads or prints recovery keys, unseal
keys, HSM PINs, root tokens, or secret values.

For rotating or revoking anything you created (operator tokens, policies, the
wrapped mount, HSM keys, recovery keys), follow
[`../../rotate-revoke.md`](../../rotate-revoke.md).

## Step 10 — Local development note

`vault server -dev` is an **in-memory, local development only** server with a
Shamir seal and no HSM, so it cannot demonstrate PKCS#11, recovery keys, seal
wrapping, or `sys/sealwrap/rewrap`; those endpoints will be absent or fail. You
may use a licensed Enterprise dev server only to check ACL policy syntax before
the change window (for example `vault policy write seal-wrap-operator <file>`),
but never as evidence that the ceremony works. Tear down any dev server you
started (`Ctrl-C`) and never point it at production storage.

## What just happened

- You confirmed the Enterprise Plus license and PKCS#11 seal, and verified that
  recovery keys (not unseal keys) protect recovery operations.
- You mounted a KV v2 engine with `options.seal_wrap = "true"` via the API,
  because the option is set at mount time and cannot be changed later, and
  confirmed the `Seal Wrap` column in `vault secrets list -detailed`.
- You inspected `sys/sealwrap/rewrap`, learned that rewrap is a background,
  restricted endpoint used after HSM key rotation or seal migration, and saw how
  `key_label`/`default_key_label` pair up during rotation.
- You rehearsed the recovery-key rekey ceremony with `-target=recovery`,
  PGP-encrypted shares, `-backup`, and `-verify` (old keys stay valid until
  verification completes).
- You ran the read-only `verify.sh` and saw where rotation and revocation steps
  live.

## Version notes

- Seal wrap and PKCS#11 auto-unseal require Vault Enterprise Plus (HSM). The
  exact license feature names shown by `sys/license/status` vary by release.
- `vault operator rekey -target=recovery` applies only to seals that support
  recovery keys; on Shamir-sealed clusters the target defaults to `barrier`.
  Confirm flags with `vault operator rekey -help` on your binary.
- The `/sys/rekey-recovery-key/init|update|verify` and
  `/sys/rekey/recovery-key-backup` endpoints, and `GET`/`POST sys/sealwrap/rewrap`,
  are documented for current Vault Enterprise releases. Older releases may lack
  `-verify` or the rewrap endpoint; check the API docs for your server version.
- `sys/seal-status` has no `seal_wrap` field; use `sys/mounts` or
  `vault secrets list -detailed` for per-mount wrapping.
- Seal migration (for example from Shamir to PKCS#11) and `vault operator init`
  key-share rules for HSM seals (`-key-shares=1 -key-threshold=1`) are
  version-sensitive and deliberately not scripted here.
