# Transit — basic runnable walkthrough

Ordered walkthrough for Transit: mount and tune, create a key, encrypt/decrypt (base64
in and out), rotate, rewrap, raise `min_decryption_version`, derived keys with `context`,
datakeys for envelope encryption, HMAC, sign/verify, then the least-privilege policies from
[`../../policies/`](../../policies/) tested with a scoped token.

> **Environment:** every command below runs against a **fresh `vault server -dev` — in-memory,
> local development only**. Keys, ciphertext, policies and tokens vanish when the process stops.
> Never use `-dev` for anything real.

## 0. Start the lab server

Terminal A:

```bash
# In-memory, local development only: data is discarded when this process exits.
vault server -dev -dev-root-token-id="<DEV_ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

Terminal B:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"   # the local dev server only
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
vault status                                 # initialized, unsealed, version 1.15+
cd secrets/transit                           # run the remaining commands from this folder
```

## 1. Mount Transit and tune the mount

```bash
vault secrets enable transit
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h transit/
vault secrets list -detailed | awk 'NR==1 || /^transit\//'
```

Transit issues **no leases** — the TTLs are conventional and do not expire keys or ciphertext.

## 2. Create the `orders` key

```bash
vault write -f transit/keys/orders                 # type defaults to aes256-gcm96
vault read transit/keys/orders | grep -E '^(type|latest_version|min_decryption_version|min_encryption_version|deletion_allowed|derived|exportable|allow_plaintext_backup|supports_encryption|supports_decryption|supports_signing)\b'
```

Expect `type: aes256-gcm96`, `latest_version: 1`, `min_decryption_version: 1`,
`min_encryption_version: 0`, `deletion_allowed: false`, `derived: false`, `exportable: false`.

## 3. Encrypt and decrypt (plaintext must be base64)

```bash
PT="$(printf '%s' 'hello transit' | base64)"       # note: printf '%s' avoids a trailing newline
CT="$(vault write -field=ciphertext transit/encrypt/orders plaintext="$PT")"
echo "$CT"                                          # vault:v1:<base64 ciphertext>

vault write -field=plaintext transit/decrypt/orders ciphertext="$CT" | base64 -d; echo
```

## 4. Rotate to version 2 and rewrap old ciphertext

```bash
vault write -f transit/keys/orders/rotate
vault read transit/keys/orders | grep -E '^(latest_version|min_decryption_version|min_encryption_version)\b'

# New encryptions already use v2; old v1 ciphertext is rewrapped WITHOUT exposing plaintext.
CT2="$(vault write -field=ciphertext transit/rewrap/orders ciphertext="$CT")"
echo "$CT2"                                         # vault:v2:<base64 ciphertext>

# Both versions still decrypt while min_decryption_version=1.
vault write -field=plaintext transit/decrypt/orders ciphertext="$CT"  | base64 -d; echo   # vault:v1 -> ok
vault write -field=plaintext transit/decrypt/orders ciphertext="$CT2" | base64 -d; echo   # vault:v2 -> ok
```

## 5. Retire version 1: raise `min_decryption_version`

```bash
vault write transit/keys/orders/config min_decryption_version=2 min_encryption_version=2 deletion_allowed=false
vault read transit/keys/orders | grep -E '^(latest_version|min_decryption_version|min_encryption_version|deletion_allowed)\b'

# Version 1 ciphertext is now refused (irreversible once you do this in production).
vault write -field=plaintext transit/decrypt/orders ciphertext="$CT" || echo "v1 ciphertext rejected as expected"
# Version 2 ciphertext still decrypts.
vault write -field=plaintext transit/decrypt/orders ciphertext="$CT2" | base64 -d; echo
```

## 6. Derived key: one key, one effective key per `context`

```bash
vault write transit/keys/payments derived=true
CTX="$(printf '%s' 'tenant-a' | base64)"            # context must be base64 too

CTP="$(vault write -field=ciphertext transit/encrypt/payments \
  plaintext="$(printf '%s' 'tenant-a balance 42' | base64)" context="$CTX")"
vault write -field=plaintext transit/decrypt/payments ciphertext="$CTP" context="$CTX" | base64 -d; echo

# A different context cannot decrypt it.
CTX_B="$(printf '%s' 'tenant-b' | base64)"
vault write -field=plaintext transit/decrypt/payments ciphertext="$CTP" context="$CTX_B" || echo "wrong context rejected as expected"
```

For convergent encryption (same plaintext + same context -> same ciphertext, leaks equality):
create a separate key with `vault write transit/keys/search derived=true convergent_encryption=true`.
Do not enable it on `payments`.

## 7. Datakey: envelope encryption

```bash
# plaintext: returns the generated data key (base64) AND its wrapped form.
vault write transit/datakey/plaintext/orders bits=256 | grep -E '^(plaintext|ciphertext)'

# wrapped: returns only the wrapped data key (stored next to the encrypted payload).
vault write transit/datakey/wrapped/orders bits=256 | grep -E '^(ciphertext|key_version)'
```

In an application: encrypt the payload locally (AES-GCM) with the plaintext data key, store the
wrapped ciphertext from `datakey/wrapped` next to it, decrypt later with
`transit/decrypt/orders`. The data key never has to be stored in clear.

## 8. HMAC and sign/verify

```bash
# HMAC with the orders key ring's HMAC key (default algorithm sha2-256).
HMAC="$(vault write -field=hmac transit/hmac/orders input="$(printf '%s' 'hello transit' | base64)")"
echo "$HMAC"                                        # vault:v2:<base64 hmac>

# Ed25519 signing key: sign and verify a small message.
vault write -f transit/keys/signing-key type=ed25519
MSG="$(printf '%s' 'approve release 2026.12' | base64)"
SIG="$(vault write -field=signature transit/sign/signing-key input="$MSG")"
echo "$SIG"                                         # vault:v1:<base64 signature>
vault write -field=valid transit/verify/signing-key input="$MSG" signature="$SIG"    # true
```

## 9. Apply the policies and test with a scoped token

```bash
vault policy write transit-app        policies/transit-app.hcl
vault policy write transit-key-admin  policies/transit-key-admin.hcl
vault policy write transit-datakey    policies/transit-datakey.hcl

vault token create -policy=transit-app -ttl=15m -display-name=transit-app -field=token > /tmp/transit-app.token
export TRANSIT_TOKEN="$(cat /tmp/transit-app.token)"

# Allowed: encrypt/decrypt/rewrap/hmac with orders, read key metadata.
VAULT_TOKEN="$TRANSIT_TOKEN" vault write -field=ciphertext transit/encrypt/orders plaintext="$PT"
VAULT_TOKEN="$TRANSIT_TOKEN" vault read transit/keys/orders | grep -E '^(type|latest_version)\b'
VAULT_TOKEN="$TRANSIT_TOKEN" vault token capabilities transit/encrypt/orders        # [update]
# Denied: key lifecycle (rotate, config, delete, create).
VAULT_TOKEN="$TRANSIT_TOKEN" vault token capabilities transit/keys/orders/rotate   # [deny]
VAULT_TOKEN="$TRANSIT_TOKEN" vault write -f transit/keys/orders/rotate || echo "rotation denied as expected"
```

## 10. Optional: the same calls over the API

Run from `secrets/transit`; the JSON bodies live in `config/`:

```bash
# Encrypt: plaintext must already be base64.
PT_B64="$(printf '%s' 'hello via api' | base64)"
curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST \
  -d "$(jq -n --arg p "$PT_B64" '{plaintext: $p}')" \
  "$VAULT_ADDR/v1/transit/encrypt/orders" | jq -r '.data.ciphertext'

# Static payload files (fill in <BASE64_ENCODED_PLAINTEXT> first):
#   curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/encrypt-request.json "$VAULT_ADDR/v1/transit/encrypt/orders"
#   curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/derived-key.json     "$VAULT_ADDR/v1/transit/keys/payments"
#   curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/derived-encrypt-request.json "$VAULT_ADDR/v1/transit/encrypt/payments"
#   curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/key-config.json      "$VAULT_ADDR/v1/transit/keys/orders/config"
```

## 11. Verify, rotate and tear down

```bash
bash verify.sh                      # read-only: mount, key metadata, key names, capabilities
```

- Rotation, rewrap, version retirement, key deletion and mount teardown:
  [`../../rotate-revoke.md`](../../rotate-revoke.md)
- Read-only checks for the finished lab: [`../../verify.sh`](../../verify.sh)

## Optional: Terraform equivalent

[`../../config/transit.tf`](../../config/transit.tf) provisions the mount
(`default_lease_ttl_seconds=3600`, `max_lease_ttl_seconds=86400`), the keys `orders`
(aes256-gcm96), `signing-key` (ed25519) and `payments` (`derived = true`), plus the
`transit-app` and `transit-key-admin` policies.

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
export TF_VAR_vault_addr="$VAULT_ADDR"
terraform init && terraform apply
```

## What just happened

1. **Key in, key never out** — `orders` was created as `aes256-gcm96`; encrypt returned
   `vault:v1:<ct>` and read of the key returned only metadata (type, versions, flags).
2. **Base64 boundary** — `plaintext`, `input` and `context` are base64 on the way in, and
   decrypt returns base64 on the way out; `printf '%s'` avoided trailing-newline mismatches.
3. **Rotation = new version** — `rotate` added version 2; `rewrap` moved old ciphertext to
   `vault:v2:...` without exposing plaintext; `min_decryption_version=2` then made all v1
   ciphertext permanently undecryptable.
4. **Derived keys** — `payments` with `derived=true` required a base64 `context` on every call;
   a different context produced a different effective key and could not decrypt.
5. **Datakeys** — `datakey/plaintext` returned a fresh key plus its wrapped form;
   `datakey/wrapped` returned only the wrapped form for envelope encryption.
6. **HMAC and signatures** — `hmac/orders` gave a keyed integrity tag; the `ed25519`
   `signing-key` produced a signature that `verify` accepted (`valid: true`).
7. **Policies** — the scoped token could encrypt/decrypt/rewrap/HMAC with `orders` and read its
   metadata, but could not rotate or configure keys; key admin and datakey are separate policies.
8. **No leases** — nothing here created a renewable lease; revoking access means revoking
   tokens, raising version floors or deleting keys.
