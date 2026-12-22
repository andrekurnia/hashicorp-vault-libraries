# Transit — encryption as a service: encrypt, decrypt, sign, HMAC, datakeys, key rotation

`secrets/transit/` covers Vault's Transit secrets engine: application data is encrypted or
signed **inside Vault** with named keys that never leave the engine. Covers encryption/
decryption, authenticated re-wrapping after key rotation, versioned key rotation and
`min_decryption_version`, key derivation (`derived`, `context`), convergent encryption,
datakey generation, HMAC and sign/verify, plus the least-privilege policy split between
applications and key administrators.

- **Edition:** Vault Community Edition (OSS). No Enterprise features are required (OSS key
  types: `aes128-gcm96`, `aes256-gcm96`, `chacha20-poly1305`, `ed25519`, `ecdsa-p256/p384/p521`,
  `rsa-2048/3072/4096`, `hmac`; CMAC, CBC, managed keys and post-quantum types are not OSS).
- **Minimum Vault version:** 1.15+ for every command shown (`auto_rotate_period` needs 1.10+;
  `vault write transit/keys/<name>/config` with `min_encryption_version` exists since 1.0;
  key `import` is out of scope here).
- **Policies:** [`policies/`](policies/) · **Walkthrough:** [`examples/basic/README.md`](examples/basic/README.md)
- **Config payloads:** [`config/`](config/) · **Verify:** [`verify.sh`](verify.sh) · **Rotate/revoke:** [`rotate-revoke.md`](rotate-revoke.md)

## What it is

Transit is a **cryptographic service**. You create a named key (`transit/keys/orders`) and then
call endpoints that use it:

- `encrypt/<name>` — plaintext in (base64), ciphertext out (`vault:v<version>:<base64>`).
- `decrypt/<name>` — ciphertext in, plaintext out (base64).
- `rewrap/<name>` — ciphertext in, ciphertext out under the **latest** key version, without
  ever exposing the plaintext.
- `hmac/<name>` / `sign/<name>` / `verify/<name>` — integrity and authenticity.
- `datakey/<type>/<name>` — a fresh data key, optionally wrapped by the named key.

The key material lives in Vault's barrier and is never returned by encrypt/decrypt/HMAC/sign
operations. Ciphertext embeds the key version (`vault:v1:`, `vault:v2:`, ...), which is what
makes zero-downtime rotation possible: old ciphertext keeps decrypting with the old version
until you raise `min_decryption_version`.

## When to use it / When NOT to use it

**Use Transit for**

- Application-level encryption ("encrypt this field/column/blob before storing it") where the
  key must never sit on the application host, in config or in an environment variable.
- Central key management with rotation, audit trail and a policy boundary per key.
- Authenticated re-wrapping of stored ciphertext after each key rotation (`rewrap`), or
  envelope encryption with per-record data keys (`datakey`).
- Signing/verifying small payloads and HMAC integrity tags.
- Derived per-tenant keys: one transit key + `context` = a distinct effective key per tenant.

**Do NOT use Transit for**

- **Bulk data or streaming encryption** — each call is an API round trip; encrypt a data key
  with `datakey` and encrypt the payload locally with that key (envelope pattern).
- **Storing secrets** — Transit does not store plaintext; that is [`secrets/kv/`](../kv/README.md).
  It stores keys only.
- **Credentials** — dynamic credentials come from [`secrets/database/`](../database/README.md)
  or the cloud engines; Transit is not a credential issuer.
- **Certificates/TLS** — use [`secrets/pki/`](../pki/README.md).
- **Key escrow/export as a habit** — `exportable=true` and `allow_plaintext_backup=true` are
  irreversible settings that undermine "keys never leave Vault". Leave them `false`.
- **Client-side encryption where Vault is unreachable** — if the app must encrypt offline, use
  a locally held key managed by another mechanism; Transit requires Vault on each operation.

## How it works

```
   app (transit-app policy)                       Vault transit/ (key "orders", aes256-gcm96)
   POST transit/encrypt/orders {plaintext: b64} ──► key version N encrypts ──► vault:vN:<ct>
   POST transit/decrypt/orders {ciphertext}     ◄── version in prefix selects key version
   POST transit/rewrap/orders  {ciphertext}     ──► vault:vN:<ct> becomes vault:vM:<ct> (latest)
   POST transit/hmac/orders    {input: b64}     ──► vault:vN:<hmac>
   POST transit/datakey/plaintext/orders        ──► {plaintext: <b64 DEK>, ciphertext: vault:vN:<wrapped>}

   key admin (transit-key-admin policy)
   POST transit/keys/orders                create key (type defaults to aes256-gcm96)
   POST transit/keys/orders/rotate         add key version N+1; old versions stay for decrypt
   POST transit/keys/orders/config         min_decryption_version / min_encryption_version /
                                           deletion_allowed / auto_rotate_period
   GET  transit/keys/orders                type, latest_version, versions, flags (no key bytes)
```

| Operation | Endpoint (mount `transit`) | Policy path + capability |
|---|---|---|
| Create key | `POST transit/keys/<name>` | `transit/keys/<name>` `create` |
| Read key metadata | `GET transit/keys/<name>` | `transit/keys/<name>` `read` |
| List keys | `LIST transit/keys` | `transit/keys` `list` |
| Rotate key | `POST transit/keys/<name>/rotate` | `transit/keys/<name>/rotate` `update` |
| Key config | `POST transit/keys/<name>/config` | `transit/keys/<name>/config` `update` |
| Delete key | `DELETE transit/keys/<name>` | `transit/keys/<name>` `delete` (only if `deletion_allowed=true`) |
| Encrypt | `POST transit/encrypt/<name>` | `transit/encrypt/<name>` `update` |
| Decrypt | `POST transit/decrypt/<name>` | `transit/decrypt/<name>` `update` |
| Rewrap | `POST transit/rewrap/<name>` | `transit/rewrap/<name>` `update` |
| Datakey | `POST transit/datakey/<plaintext\|wrapped>/<name>` | `transit/datakey/<type>/<name>` `update` |
| HMAC | `POST transit/hmac/<name>(/<algorithm>)` | `transit/hmac/<name>` `update` |
| Sign / Verify | `POST transit/sign/<name>` / `transit/verify/<name>` | `transit/sign/<name>` / `transit/verify/<name>` `update` |

**Encrypt and decrypt are both `update`.** Policies grant `update` (not `read`) on the
`encrypt/`, `decrypt/`, `rewrap/`, `hmac/`, `datakey/` paths. Note the subtlety: calling
`encrypt/<name>` with `create` capability can silently create a missing key with defaults;
granting only `update` avoids that.

**Ciphertext format.** `vault:v<version>:<base64>`. `decrypt` reads the version from the prefix
and uses that key version; it fails if the version is below `min_decryption_version` or above
the latest version. `rewrap` re-encrypts under the latest version (or `min_encryption_version`
if higher) without returning plaintext.

**Rotation** adds a version to the key ring. It never changes old versions, and old ciphertext
keeps decrypting. Two settings control the window:

- `min_decryption_version` — refuse to decrypt (or verify) anything older than this version.
- `min_encryption_version` — force new encrypt/sign/HMAC calls onto a version ≥ this value
  (must be `0`, meaning latest, or ≥ `min_decryption_version`).

Tighten `min_decryption_version` only after every stored ciphertext has been rewrapped (or is
expired): ciphertext older than that version becomes permanently undecryptable.

**Derived keys and convergence.** With `derived=true`, every encrypt/decrypt/rewrap/datakey
call must carry `context` (base64). Vault derives a distinct key per (key version, context),
so one key behaves like many isolated keys. `convergent_encryption=true` (requires
`derived=true`) makes equal plaintext + equal context produce **equal ciphertext** — useful for
searchable equality, but it leaks which records share a value. Never combine convergent
encryption with low-entropy plaintexts (like passwords or PINs).

**Leases and TTLs.** Transit issues no leases: encrypt/decrypt return data, not credentials.
The mount is still tuned (`vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h transit/`)
for uniformity; the TTLs do not expire keys or ciphertext. Key lifetime is controlled by
rotation (`rotate`, `auto_rotate_period`) and by the `min_*_version` thresholds.

**No key export by default.** `exportable` and `allow_plaintext_backup` are `false` and are
one-way switches: once set to `true` they cannot be disabled. Do not enable them on keys that
protect production data.

## Prerequisites

- Vault OSS 1.15+ (`vault version`) on `PATH`; `base64` and optionally `jq`.
- A lab server: `vault server -dev -dev-listen-address="127.0.0.1:8200"` — **in-memory, local
  development only**. Keys, ciphertext, policies and tokens vanish with the process.
- Shell variables (placeholders only):

```bash
export VAULT_ADDR="<VAULT_ADDR>"     # e.g. http://127.0.0.1:8200 for the local dev server only
export VAULT_TOKEN="<TOKEN>"         # dev root token for a throwaway server; never commit a real token
```

- Nothing else: Transit has no external dependency (unlike PKI/DNS or Database/servers).

## Step-by-step walkthrough

The full runnable sequence, including rotation, derived keys, datakey, HMAC and policies, is in
[`examples/basic/README.md`](examples/basic/README.md). Summary:

```bash
# 1. Mount and tune (TTLs are conventional; Transit issues no leases).
vault secrets enable transit
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h transit/

# 2. Create the key (type defaults to aes256-gcm96) and read its metadata.
vault write -f transit/keys/orders
vault read transit/keys/orders            # latest_version=1, min_decryption_version=1, deletion_allowed=false

# 3. Encrypt / decrypt. plaintext must be base64; ciphertext is vault:v1:...
CT="$(vault write -field=ciphertext transit/encrypt/orders plaintext="$(printf '%s' 'hello transit' | base64)")"
echo "$CT"                                # vault:v1:<base64>
vault write -field=plaintext transit/decrypt/orders ciphertext="$CT" | base64 -d; echo

# 4. Rotate to version 2, then rewrap old ciphertext without exposing plaintext.
vault write -f transit/keys/orders/rotate
CT2="$(vault write -field=ciphertext transit/rewrap/orders ciphertext="$CT")"
echo "$CT2"                               # vault:v2:<base64>
vault read transit/keys/orders            # latest_version=2, min_decryption_version still 1

# 5. Retire version 1 after everything is rewrapped: decrypting v1 ciphertext now fails.
vault write transit/keys/orders/config min_decryption_version=2 min_encryption_version=2 deletion_allowed=false

# 6. Derived key: one key, many contexts. context must be base64.
vault write transit/keys/payments derived=true
CTX="$(printf '%s' 'tenant-a' | base64)"
CTP="$(vault write -field=ciphertext transit/encrypt/payments plaintext="$(printf '%s' 'tenant-a balance 42' | base64)" context="$CTX")"
vault write -field=plaintext transit/decrypt/payments ciphertext="$CTP" context="$CTX" | base64 -d; echo

# 7. Datakey (envelope pattern): Vault returns a fresh key, plaintext or wrapped.
vault write transit/datakey/plaintext/orders bits=256 | grep -E '^(plaintext|ciphertext)'

# 8. HMAC and sign/verify.
vault write -field=hmac transit/hmac/orders input="$(printf '%s' 'hello transit' | base64)"
vault write -f transit/keys/signing-key type=ed25519
SIG="$(vault write -field=signature transit/sign/signing-key input="$(printf '%s' 'approve' | base64)")"
vault write -field=valid transit/verify/signing-key input="$(printf '%s' 'approve' | base64)" signature="$SIG"
```

API payloads from [`config/`](config/) (`encrypt-request.json`, `key-config.json`,
`derived-key.json`, `derived-encrypt-request.json`):

```bash
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/encrypt-request.json "$VAULT_ADDR/v1/transit/encrypt/orders"
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/key-config.json     "$VAULT_ADDR/v1/transit/keys/orders/config"
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/derived-key.json   "$VAULT_ADDR/v1/transit/keys/payments"
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/derived-encrypt-request.json "$VAULT_ADDR/v1/transit/encrypt/payments"
```

Policies ([`policies/`](policies/)), each commented line by line:

- [`policies/transit-app.hcl`](policies/transit-app.hcl) — application: encrypt, decrypt,
  rewrap, HMAC with `orders`, and read the key's metadata. No rotate, no config, no delete.
- [`policies/transit-key-admin.hcl`](policies/transit-key-admin.hcl) — key lifecycle: create,
  read, rotate, config and (only when enabled) delete keys, list key names. No crypto use.
- [`policies/transit-datakey.hcl`](policies/transit-datakey.hcl) — envelope encryption:
  generate datakeys wrapped/plaintext with `orders` only.

```bash
vault policy write transit-app        policies/transit-app.hcl
vault policy write transit-key-admin  policies/transit-key-admin.hcl
vault policy write transit-datakey    policies/transit-datakey.hcl

vault token create -policy=transit-app -ttl=15m -display-name=transit-app -field=token > /tmp/transit-app.token
VAULT_TOKEN="$(cat /tmp/transit-app.token)" vault token capabilities transit/encrypt/orders    # [update]
VAULT_TOKEN="$(cat /tmp/transit-app.token)" vault token capabilities transit/keys/orders/rotate # [deny]
```

## Verification

Read-only checks (never print key material or plaintext):

```bash
vault secrets list -detailed | awk 'NR==1 || /^transit\//'
vault read transit/keys/orders            # type, latest_version, min_decryption_version, min_encryption_version, flags
vault list transit/keys                   # key names only
vault token capabilities transit/encrypt/orders   # [update] or [deny]
```

Expected on a freshly created `orders` key: `type: aes256-gcm96`, `latest_version: 1`,
`min_decryption_version: 1`, `min_encryption_version: 0`, `deletion_allowed: false`,
`derived: false`, `exportable: false`, `allow_plaintext_backup: false`. After the walkthrough:
`latest_version: 2`, `min_decryption_version: 2`, `min_encryption_version: 2`.

Run the automated read-only checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

## Rotation and revocation

- **Rotate the key** — `vault write -f transit/keys/orders/rotate`. Old versions remain usable
  for decrypt; new encrypted values use the new version. Automate with
  `auto_rotate_period="720h"` (minimum 1 hour) in `transit/keys/orders/config`.
- **Rewrap stored ciphertext** — `vault write transit/rewrap/orders ciphertext=...` for every
  stored value. Batch jobs can send `batch_input`; plaintext never appears.
- **Retire old versions** — once everything is rewrapped (or expired), set
  `min_decryption_version` (and usually `min_encryption_version`) to the new version. Ciphertext
  below that version can no longer be decrypted; this is irreversible.
- **Compromise response** — rotate immediately, rewrap everything you control, raise
  `min_decryption_version` to the new version so stolen old ciphertext cannot be decrypted with
  the old version, and treat data encrypted before the compromise as exposed if the old key
  version itself may have leaked.
- **Revoke access** — Transit has no leases; revoke the **tokens** that hold `transit-app`
  (`vault token revoke` / `-accessor`), and delete or tighten policies.
- **Delete a key** — set `deletion_allowed=true` via `transit/keys/orders/config`, then
  `vault delete transit/keys/orders`. Every ciphertext made with that key becomes permanently
  undecryptable. `deletion_allowed` can be reset to `false` before the delete.
- **Teardown** — `vault secrets disable transit/` destroys all keys on the mount (and all data
  encrypted under them becomes unrecoverable); delete policies.

Full commands and verification of removal are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `permission denied` on `transit/encrypt/orders` | Policy granted `read` (or nothing) on the encrypt path; encrypt/decrypt need `update`. | Grant `capabilities = ["update"]` on `transit/encrypt/<name>` (and `decrypt`, `rewrap`). |
| `illegal base64 data` on encrypt/decrypt input | `plaintext`/`input`/`context` passed as raw text instead of base64. | Encode: `plaintext="$(printf '%s' 'text' | base64)"`. The output of decrypt is base64 too — decode it. |
| `encryption key not found` | Key name typo, or the key was never created (an `update`-only policy cannot auto-create). | Create the key as key admin (`vault write -f transit/keys/<name>`), check `vault list transit/keys`. |
| Decrypt/verify fails with a key-version error (version disallowed by policy, or version not found) | Ciphertext version is below `min_decryption_version` or above `latest_version`. | Lower `min_decryption_version` if the version must still be read; otherwise the value was retired — re-encrypt from source. |
| `missing context` / `context is required` | `context` omitted on a `derived=true` key (or a context provided on a non-derived key). | Send the same base64 `context` used at encrypt time on decrypt/rewrap/datakey; keep contexts stable per tenant/record. |
| `key type ... does not support convergent encryption` | `convergent_encryption=true` set without `derived=true`. | Create the key with both `derived=true convergent_encryption=true` (or drop convergent). |
| `min_encryption_version` rejected | Value is non-zero and below `min_decryption_version`. | Set `min_encryption_version=0` (use latest) or ≥ `min_decryption_version`. |
| `vault delete transit/keys/orders` fails with a deletion-not-allowed error | `deletion_allowed` is `false` (the default). | `vault write transit/keys/orders/config deletion_allowed=true`, then delete; otherwise leave the key rotated and unused. |
| `signature verification failed` / `valid: false` | Wrong key, wrong input encoding, or input changed. | Re-encode input with `printf '%s'` (no trailing newline) and base64; verify with the same key name. |

## Security notes

- **Split crypto from key management.** Applications get `transit-app`-style policies (use
  keys); only operators get `transit-key-admin` (rotate/config/delete). An app that can rotate
  or delete keys can sabotage or downgrade its own protection.
- **Never export what you do not have to.** `exportable=true` and `allow_plaintext_backup=true`
  are irreversible; keep them `false`. Grant nobody the `export` path unless there is a
  documented, reviewed requirement.
- **Rotate on a schedule and finish the job.** Rotation without rewrap leaves data on old
  versions; `min_decryption_version` without rewrap destroys data. Pair rotate + rewrap +
  raise-min as one runbook ([`rotate-revoke.md`](rotate-revoke.md)).
- **Convergent encryption leaks equality.** Use it only where "same input ⇒ same ciphertext" is
  required, with high-entropy inputs and a per-record context.
- **One key per data domain, not one key for everything.** Separate keys (`orders`, `payments`,
  `signing-key`) give separate policies, rotation schedules and blast radii.
- **Contexts are not secrets but must be stable.** They isolate derived keys per tenant/record;
  losing a context makes that data unrecoverable.
- **Audit every operation.** Transit calls appear in audit logs with the key name and version
  (never the plaintext); alert on unexpected decrypt volume or decrypts by unusual tokens.
- **TLS to Vault is mandatory for Transit.** The API carries plaintext on the way in and out;
  without TLS the service offers no protection.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verify: [`verify.sh`](verify.sh) · Rotate/revoke: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling engines: [`secrets/kv/`](../kv/README.md),
  [`secrets/pki/`](../pki/README.md),
  [`secrets/database/`](../database/README.md)
- Foundations: [`vault-core/`](../../vault-core/README.md) (tokens, leases, policy language)
- Delivery: [`integrations/vault-agent/`](../../integrations/vault-agent/README.md),
  [`integrations/vault-secrets-operator/`](../../integrations/vault-secrets-operator/README.md)
- Use cases: [C1.7 Transit encrypt and decrypt](../../use-cases/common/C1.7-transit-encrypt-decrypt.md),
  [M1.5 Terraform provider secrets at apply](../../use-cases/mid/M1.5-terraform-provider-secrets-at-apply.md)
