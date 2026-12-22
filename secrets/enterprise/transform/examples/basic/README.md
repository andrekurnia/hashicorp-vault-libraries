# Transform — basic walkthrough (Vault Enterprise)

> **Scope and safety:** this walkthrough runs against a Vault Enterprise cluster you own (dev or lab) that is licensed for the ADP Transform module. It enables the `transform` mount, creates one role, one custom template, four transformations, and a short-lived application token. Every value below is fake (`4111-1111-1111-1111` test card format, `123-456-789` made-up account number, `changeme`-style placeholders) — never encode real customer data in a walkthrough. Run the commands from `secrets/enterprise/transform/examples/basic/`; paths are relative to `secrets/enterprise/transform/`.

**Prerequisite:** a **Vault Enterprise** licensed cluster (or HCP Vault Dedicated) with the **ADP Transform** module enabled, and the Vault CLI pointed at it. Transform is not available in Vault Community Edition; Step 1 fails fast if the module is not licensed.

## Prerequisites

- Vault Enterprise cluster licensed for ADP Transform, reachable at `<VAULT_ADDR>`.
- The Vault CLI on `PATH` (the walkthrough uses `VAULT_ADDR`, `VAULT_CACERT`, `VAULT_TOKEN`).
- Operator (root) token for setup, plus the ability to create short-lived tokens.
- ACL policy files: [`../../policies/transform-admin.hcl`](../../policies/transform-admin.hcl) and [`../../policies/payments-app.hcl`](../../policies/payments-app.hcl).
- Setup payloads in [`../../config/`](../../config/): `role-payments.json`, `template-acct-number.json`, `transform-fpe-ccn.json`, `transform-fpe-acct.json`, `transform-masking-ccn.json`, `transform-tokenization-ccn.json`, `encode-acct-fpe.json`.
- No external database is needed: tokenization uses the default `builtin/internal` store.

## Step 1 — Set the operator context and confirm the engine can be enabled

```bash
export VAULT_ADDR="<VAULT_ADDR>"
# export VAULT_CACERT="<CA_CERT_PATH>"   # only if the cluster uses a private CA
export VAULT_TOKEN="<ROOT_TOKEN>"

vault version
# expect the output to end in "+ent"

vault read -format=json sys/license/status | grep -o '"Transform"' | head -n 1
# expect: "Transform" (feature name may differ by license tier; if the enable below succeeds, the module is present)
```

## Step 2 — Write the ACL policies

```bash
vault policy write transform-admin ../../policies/transform-admin.hcl
vault policy write payments-app ../../policies/payments-app.hcl

vault policy list
```

`payments-app` can only call `transform/encode/payments`, `transform/decode/payments`, and `transform/decode/payments/*`. Everything else in the engine is operator-only.

## Step 3 — Enable the Transform engine at `transform/` with explicit TTLs

```bash
vault secrets enable -path=transform -default-lease-ttl=1h -max-lease-ttl=24h transform
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h transform/
```

Transform issues no leases of its own, but the mount is tuned explicitly like every engine in this library. If `vault secrets enable` returns a license error, stop: this cluster is not licensed for the ADP Transform module.

## Step 4 — Create the role, the custom template, and the four transformations

The role must exist before `allowed_roles` can reference it.

```bash
# 4a. Role: binds encode/decode calls to the transformations it lists.
vault write transform/role/payments @../../config/role-payments.json

# 4b. Custom regex template: three groups of three digits separated by dashes,
#     numeric alphabet, and a named decode format that returns only the last group.
vault write transform/template/acct-number @../../config/template-acct-number.json

# 4c. FPE on the built-in credit-card template, internal tweak (FF1).
vault write transform/transformations/fpe/ccn-fpe @../../config/transform-fpe-ccn.json

# 4d. FPE on the custom account-number template.
vault write transform/transformations/fpe/acct-fpe @../../config/transform-fpe-acct.json

# 4e. One-way masking with character X.
vault write transform/transformations/masking/ccn-masking @../../config/transform-masking-ccn.json

# 4f. Tokenization with the built-in internal store and a 720h mapping TTL.
vault write transform/transformations/tokenization/ccn-tokenization @../../config/transform-tokenization-ccn.json

vault read transform/role/payments
vault list transform/transformation
```

The same six writes plus the mount setup are wrapped in [`../../config/transform-setup.sh`](../../config/transform-setup.sh).

## Step 5 — Mint a short-lived application token

```bash
APP_TOKEN="$(vault token create -policy=payments-app -ttl=1h -renewable=false -field=token)"
VAULT_TOKEN="$APP_TOKEN" vault token lookup | grep -E 'ttl|policies'
```

Every encode/decode command below runs with `VAULT_TOKEN="$APP_TOKEN"` so the least-privilege policy is exercised, not root.

## Step 6 — FPE with the built-in credit-card template

```bash
CCN_ENCODED="$(VAULT_TOKEN="$APP_TOKEN" vault write -field=encoded_value transform/encode/payments \
  value=4111-1111-1111-1111 transformation=ccn-fpe)"
echo "encoded: $CCN_ENCODED"
# expect: a 16-digit card-shaped value with the same dashes as the input

VAULT_TOKEN="$APP_TOKEN" vault write -field=decoded_value transform/decode/payments \
  value="$CCN_ENCODED" transformation=ccn-fpe
# expect: 4111-1111-1111-1111
```

The encoded value has the same length and numeric alphabet as the input because FF1 is format-preserving; Vault does not store it.

## Step 7 — FPE with the custom template and a named decode format

```bash
ACCT_ENCODED="$(VAULT_TOKEN="$APP_TOKEN" vault write -field=encoded_value transform/encode/payments \
  @../../config/encode-acct-fpe.json)"
echo "encoded account: $ACCT_ENCODED"
# expect: ddd-ddd-ddd (three groups of digits, same shape as 123-456-789)

# Full decode.
VAULT_TOKEN="$APP_TOKEN" vault write -field=decoded_value transform/decode/payments \
  value="$ACCT_ENCODED" transformation=acct-fpe
# expect: 123-456-789

# Partial decode using the template's "last-three" decode format.
VAULT_TOKEN="$APP_TOKEN" vault write -field=decoded_value transform/decode/payments/last-three \
  value="$ACCT_ENCODED" transformation=acct-fpe
# expect: 789
```

[`../../config/encode-acct-fpe.json`](../../config/encode-acct-fpe.json) holds the encode body (`value`, `transformation`) for this step.

## Step 8 — Masking is one-way

```bash
CCN_MASKED="$(VAULT_TOKEN="$APP_TOKEN" vault write -field=encoded_value transform/encode/payments \
  value=4111-1111-1111-1111 transformation=ccn-masking)"
echo "masked: $CCN_MASKED"
# expect: a card-shaped value made of X characters (the configured masking_character)

VAULT_TOKEN="$APP_TOKEN" vault write transform/decode/payments \
  value="$CCN_MASKED" transformation=ccn-masking \
  || echo "decode of a masked value fails as expected (masking is one-way)"
```

## Step 9 — Tokenization

```bash
CCN_TOKEN="$(VAULT_TOKEN="$APP_TOKEN" vault write -field=encoded_value transform/encode/payments \
  value=4111-1111-1111-1111 transformation=ccn-tokenization ttl=24h)"
echo "token: $CCN_TOKEN"
# expect: an opaque Base58-looking token, NOT a card-shaped value

VAULT_TOKEN="$APP_TOKEN" vault write -field=decoded_value transform/decode/payments \
  value="$CCN_TOKEN" transformation=ccn-tokenization
# expect: 4111-1111-1111-1111
```

The token maps to the original value in the `builtin/internal` store for up to the `max_ttl` of the transformation (720h) or the per-call `ttl` (24h here), whichever is shorter.

## Step 10 — Inspect and rotate the tokenization key ring (operator)

```bash
vault read transform/tokenization/keys/ccn-tokenization
# note latest_version (starts at 1) and min_decryption_version (starts at 1)

vault write -f transform/tokenization/keys/ccn-tokenization/rotate
vault read transform/tokenization/keys/ccn-tokenization
# expect latest_version to increment

vault write transform/tokenization/keys/ccn-tokenization/config \
  min_decryption_version=1 auto_rotate_period=720h
vault read transform/tokenization/keys/ccn-tokenization | grep -E 'min_decryption_version|auto_rotate_period'

# Tokens issued before the rotation still decode while min_decryption_version stays 1.
VAULT_TOKEN="$APP_TOKEN" vault write -field=decoded_value transform/decode/payments \
  value="$CCN_TOKEN" transformation=ccn-tokenization
# expect: 4111-1111-1111-1111
```

Raising `min_decryption_version` above the version that created an old token would make that token undecodable. `trim` permanently forgets versions and is covered in [`../../rotate-revoke.md`](../../rotate-revoke.md).

## Step 11 — Least-privilege checks

```bash
VAULT_TOKEN="$APP_TOKEN" vault token capabilities transform/encode/payments   # expect: update
VAULT_TOKEN="$APP_TOKEN" vault token capabilities transform/role/payments     # expect: deny

VAULT_TOKEN="$APP_TOKEN" vault read transform/role/payments \
  || echo "denied as expected: app cannot read roles"
VAULT_TOKEN="$APP_TOKEN" vault list transform/transformation \
  || echo "denied as expected: app cannot list transformations"
```

## Step 12 — Verification

```bash
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only: it inspects mount metadata, role/template/transformation configuration, tokenization key metadata, and token capabilities. It never calls encode or decode and never prints a data value.

## Step 13 — Teardown

Full rotation, revocation, and verification-of-removal procedures are in [`../../rotate-revoke.md`](../../rotate-revoke.md). The short version:

```bash
vault token revoke "$APP_TOKEN"

# Dependency order: role first, then transformations, then the custom template.
vault delete transform/role/payments
vault delete transform/transformation/ccn-fpe
vault delete transform/transformation/ccn-masking
vault delete transform/transformation/ccn-tokenization
vault delete transform/transformation/acct-fpe
vault delete transform/template/acct-number

vault policy delete payments-app
vault policy delete transform-admin

# Destroys all remaining keys and tokenization mappings in the mount. Irreversible.
vault secrets disable transform/
```

## What just happened

- **One engine, three data-protection modes.** FPE (`ccn-fpe`, `acct-fpe`) returned format-preserving ciphertext; masking (`ccn-masking`) returned a one-way `X`-substituted value that could not be decoded; tokenization (`ccn-tokenization`) returned an opaque token and stored the mapping in the built-in internal store.
- **The role is the application's boundary.** Every application call targeted `transform/encode/payments` or `transform/decode/payments` — the role name, not the transformation name. The requested transformation (`ccn-fpe`, …) travelled in the request body, and both the role's `transformations` list and the transformation's `allowed_roles` had to agree before the call was accepted.
- **Templates shape FPE.** `builtin/creditcardnumber` kept 16 digits card-shaped; the custom regex template captured three groups of three digits and produced `ddd-ddd-ddd`. Its `decode_formats` entry `last-three` turned the same ciphertext into just the last group via `transform/decode/payments/last-three` without a separate code path in the app.
- **`tweak_source=internal` meant zero tweak handling in the app.** Vault generated the tweak once per transformation and never returned it; callers only supply value and transformation.
- **Tokenization is stateful.** Decode worked because Vault looked up the token in the store; rotating the tokenization key ring incremented `latest_version` while `min_decryption_version=1` kept the earlier token decodable.
- **Least privilege held.** The app token could `update` the encode/decode role paths and nothing else: role reads, transformation listing, and policy management were denied at the ACL layer.
- **No leases were involved.** Transform creates no leases; the only credential to manage is the application token itself.

## Version notes to confirm

- **FF1 vs FF3-1:** new FPE transformations use FF1; FF3-1 is deprecated as of Vault 2.2.0. The `fpe_algorithm` field reported by `vault read transform/transformation/<name>` shows the algorithm on versions that expose it. [`../../verify.sh`](../../verify.sh) treats that field as optional.
- **License feature name:** `sys/license/status` reports feature strings that vary by license tier and Vault version. If `"Transform"` does not appear literally, check the raw output before assuming the module is missing — the `vault secrets enable` result is authoritative.
- **`allowed_roles` on transformations** is honoured by current Enterprise versions; confirm on older versions by reading the transformation back after Step 4.
- **Tokenization snapshot/restore** endpoints (`transform/transformations/tokenization/snapshot/:name`, `/restore/:name`) and `export-decoded` exist for backup/migration; exercise them in a lab before relying on them in production.
- **Decode request shape:** decode accepts `transformation` in the body; with a single transformation in the role some versions allow omitting it. The walkthrough always passes it explicitly so behaviour is identical across versions.
- **`auto_rotate_period`** must be `"0"` (disabled) or at least `1h`; values such as `30m` are rejected.
