# Transform — Vault Enterprise format-preserving encryption, masking, and tokenization

**Vault Enterprise** — requires a valid Vault Enterprise license with the **Advanced Data Protection (ADP) Transform** module enabled (or HCP Vault Dedicated). The Transform secrets engine is not available in Vault Community Edition.

- **Edition:** Vault Enterprise with the ADP Transform module. If the module is not licensed, `vault secrets enable transform` fails with a license error.
- **Core API/CLI verified:** `vault secrets enable transform`, `transform/role/:name`, `transform/transformations/{fpe,masking,tokenization}/:name`, `transform/transformation/:name`, `transform/template/:name`, `transform/alphabet/:name`, `transform/encode/:role_name`, `transform/decode/:role_name(/:decode_format)`, `transform/rewrap/:role_name`, `transform/tokenization/keys/:name/{rotate,config,trim}`, `transform/wrapping_key` (Vault Transform API docs).
- **What this folder contains:** two ACL policies in `policies/` (operator and least-privilege application), JSON payloads and a setup script in `config/`, a runnable walkthrough in `examples/basic/README.md`, a read-only [verify.sh](verify.sh), and [rotate-revoke.md](rotate-revoke.md).

## What it is

The Transform secrets engine performs **data transformation without storing the plaintext**. You hand it a value, it returns a transformed value; the original is never written to Vault's storage (except that tokenization stores a mapping, not the plaintext in the clear — see below). Three transformation types are covered here:

| Type | Reversible? | Output shape | Use case |
| --- | --- | --- | --- |
| **FPE** (format-preserving encryption) | Yes | Same length and alphabet as the input (a 16-digit card stays 16 digits) | Encrypt card numbers / account numbers in databases and logs while keeping downstream systems that expect the original format working. |
| **Masking** | No (one-way) | Input with characters replaced by a masking character (default `*`) | Showing a reference to a customer without exposing the value. `decode` on a masked value fails by design. |
| **Tokenization** | Yes | An opaque Base58 token that is **not** format-preserving | Replacing a value with a random-looking reference that is safe to share with systems that do not need the original. Requires the mapping to be stored and the token to be presented back for decode. |

The pieces fit together like this:

- **Alphabet** — the character set FPE is allowed to emit (`builtin/numeric`, `builtin/alphanumeric`, … or a custom one).
- **Template** — how to locate and format the sensitive part inside a value (`builtin/creditcardnumber`, `builtin/socialsecuritynumber`, or a custom regex template).
- **Transformation** — the named operation that ties a type (`fpe`, `masking`, `tokenization`) to a template and, optionally, restricts which roles may use it (`allowed_roles`).
- **Role** — the name applications call in `transform/encode/<role>` and `transform/decode/<role>`. A role lists the transformations it may use; transformations listed in `allowed_roles` only accept calls through those roles. Roles are the unit you bind to ACL policy paths.

## When to use it / When NOT to use it

Use Transform when:

- You need **format-preserving encryption** driven by policy and audited by Vault (payment card numbers, account numbers, national IDs in fields whose format cannot change).
- You need **data masking** for display, analytics, or lower environments without keeping a reversible secret in the app.
- You need **tokenization** so an app can swap a sensitive value for a token, store the token instead of the value, and decode it later only when authorized.
- You want key material and crypto operations to live in Vault Enterprise instead of in each application, with Key Rotation, re-wrapping, and audit.

Do NOT use Transform when:

- You are not licensed for the ADP Transform module (Community Edition, or an Enterprise license without the module).
- You simply need small arbitrary secrets stored (use [KV](../../../secrets/kv/README.md)) or general authenticated encryption of payloads at rest (use [Transit](../../../secrets/transit/README.md), which also supports convergent encryption and key derivation).
- You need **public-key** operations or certificates — use [PKI](../../../secrets/pki/README.md).
- You expect to search on ciphertext or do range queries on transformed values — FPE values are deterministic only with convergent tokenization and tweaks; plan your query patterns before choosing a type.
- Your data is already protected inside an application that owns its own KMS and you only need key custody — a key management engine or Vault's `managed_key` features (Enterprise ADP) may fit better.

## How it works

```text
                 operator / setup                          application (payments-app policy)
        +-----------------------------------+       +-------------------------------------------+
        | transform/role/payments           |       | POST transform/encode/payments            |
        |   transformations = [ccn-fpe,     |       |   value=4111-1111-1111-1111               |
        |     ccn-masking,                  |       |   transformation=ccn-fpe                  |
        |     ccn-tokenization, acct-fpe]   |       |        |                                  |
        +----------------+------------------+       |        v                                  |
                         | binds                    |  +-------------------+   FPE: FF1 cipher   |
                         v                          |  | role "payments"   |--> with internal    |
        +-----------------------------------+       |  +---------+---------+   tweak             |
        | transformation ccn-fpe            |<------+            |                                  |
        |   type=fpe                        |       |            v                                  |
        |   template=builtin/creditcardnumber|      |  encoded_value (same format, 16 digits)      |
        |   tweak_source=internal           |       |  returned to caller, NOT stored by Vault     |
        |   allowed_roles=[payments]        |       +-------------------------------------------+
        +-----------------------------------+       +-------------------------------------------+
                         |                          | POST transform/decode/payments            |
                         v                          |   value=<encoded_value>                   |
        +-----------------------------------+       |   transformation=ccn-fpe                  |
        | template builtin/creditcardnumber |       |        |                                  |
        | alphabet builtin/numeric (internal)|      |        v                                  |
        +-----------------------------------+       |  decoded_value = original digits          |
                                                    +-------------------------------------------+

   Tokenization adds state:  encode -> token (Base58) + mapping stored in store "builtin/internal"
                                        decode -> looks up mapping, returns verbatim input (or fails after max_ttl)

   Masking is one-way:       encode -> masked value with masking_character; decode -> error
```

Key mechanics:

- **FPE algorithm.** New FPE transformations use FF1. FF3-1 is deprecated as of Vault 2.2.0; existing FF3-1 ciphertexts can be migrated to FF1 with `transform/rewrap/<role>` (`value`, `transformation` for the destination, `decode_transformation` for the source, optional `tweak`/`decode_tweak`). FF1 requirements: at least 2 characters in the captured groups and the alphabet raised to the captured length must be at least 1,000,000 (the built-in credit-card template over numeric digits satisfies this).
- **Tweak sources.**
  - `supplied` (default for FPE): the caller supplies a base64 `tweak` on encode and must supply the same tweak on decode.
  - `generated`: Vault generates a tweak per encode and returns it alongside the encoded value; the application must store the tweak and present it on decode.
  - `internal`: Vault generates one tweak per transformation, never returns it, and reuses it. Callers need no tweak handling; identical inputs encode identically. Used for all FPE transformations in this folder.
- **Templates.** Custom templates are `type=regex` only. `pattern` locates the sensitive groups, `encode_format` reassembles the encoded value (`$1-$2-$3`), optional `decode_formats` map names to formats (for example `last-three='$3'` lets a caller request only part of the decoded value via `transform/decode/<role>/last-three`). `builtin/creditcardnumber`, `builtin/socialsecuritynumber`, and `builtin/any` are built in; `builtin/any` is the default and only valid template for tokenization. Built-in resources cannot be deleted.
- **Masking.** Non-reversible; `masking_character` defaults to `*` and is set to `X` in the example transformation so masked output is visually distinct.
- **Tokenization.** Stateful. `mapping_mode` is `default` (or `exportable` for moving mappings between clusters), `max_ttl` is the lifetime of a mapping (default `0` = never expires; the example uses `720h`), `stores` defaults to `["builtin/internal"]` (external PostgreSQL/MySQL/MSSQL stores exist for shared state; convergent tokenization is not supported with imported keys). Tokenized inputs are not processed by templates or alphabets, and decode returns the original input verbatim.
- **Key rotation.** Tokenization key rings are addressed via `transform/tokenization/keys/<transform_name>`: `rotate`, `config` (`min_decryption_version`, `auto_rotate_period` — disabled with `"0"`, otherwise at least `1h`), `trim` (`min_available_version`), and read for `latest_version`, `min_available_version`, `min_decryption_version`, `auto_rotate_period`.
- **Dependency guards.** A transformation cannot be deleted while a role lists it; a template cannot be deleted while a transformation uses it; an alphabet cannot be deleted while a template uses it. Roles can always be deleted safely.
- **No leases.** Transform issues no leases of its own. The mount is still created with explicit `default_lease_ttl`/`max_lease_ttl` here for consistency with the other engines in this library.

Core endpoints used (from the Vault Transform API documentation):

| Purpose | Endpoint | Method |
| --- | --- | --- |
| Role | `transform/role/:name` | POST / GET / DELETE |
| Role list | `transform/role` | LIST |
| Create transformation | `transform/transformations/fpe/:name`, `.../masking/:name`, `.../tokenization/:name` | POST |
| Read / delete / list transformations | `transform/transformation/:name`, `transform/transformation` | GET / DELETE / LIST |
| Template | `transform/template/:name`, `transform/template` | POST / GET / DELETE / LIST |
| Alphabet | `transform/alphabet/:name`, `transform/alphabet` | POST / GET / DELETE / LIST |
| Encode | `transform/encode/:role_name` | POST |
| Decode | `transform/decode/:role_name`, `transform/decode/:role_name/:decode_format` | POST |
| Re-wrap | `transform/rewrap/:role_name` | POST |
| Tokenization keys | `transform/tokenization/keys/:transform_name` + `/rotate`, `/config`, `/trim` | GET / POST |

## Prerequisites

- A **Vault Enterprise** cluster (or HCP Vault Dedicated) licensed for the **ADP Transform** module. The walkthrough enables `transform` and stops if the license check fails.
- Vault CLI on `PATH` with `VAULT_ADDR`, `VAULT_CACERT` (if needed), and `VAULT_TOKEN` set; root or an equivalent operator token for setup.
- The operator and application ACL policies: [`policies/transform-admin.hcl`](policies/transform-admin.hcl) and [`policies/payments-app.hcl`](policies/payments-app.hcl).
- Setup payloads in [`config/`](config/): `role-payments.json`, `template-acct-number.json`, `transform-fpe-ccn.json`, `transform-fpe-acct.json`, `transform-masking-ccn.json`, `transform-tokenization-ccn.json`.
- No database is needed: tokenization uses the default `builtin/internal` store.
- All demonstration values are fake placeholders (`4111-1111-1111-1111` is the standard test card format; `123-456-789` is a made-up account number). Never encode real customer data in a lab walkthrough.

## Step-by-step walkthrough

The runnable sequence with every command, expected output, and teardown is in [`examples/basic/README.md`](examples/basic/README.md). In summary:

1. Confirm the cluster is Vault Enterprise with the Transform module by enabling the engine at `transform/` with explicit TTLs (`-default-lease-ttl=1h -max-lease-ttl=24h`, then `vault secrets tune`).
2. Write the two ACL policies.
3. Create the `payments` role, the custom `acct-number` regex template, and four transformations: `ccn-fpe` (FF1 on the built-in credit-card template, internal tweak), `acct-fpe` (the custom template), `ccn-masking` (one-way masking with `X`), `ccn-tokenization` (tokenization, `max_ttl=720h`).
4. Mint a short-lived `payments-app` token (`-ttl=1h -renewable=false`) and encode/decode a test card number through `transform/encode/payments` and `transform/decode/payments`.
5. Encode a value with the custom template and decode only its last group with `transform/decode/payments/last-three`.
6. Mask a test card number and observe that decoding it fails.
7. Tokenize a test card number, decode it back, and confirm the token is an opaque string rather than a card-shaped value.
8. As operator, inspect and rotate the tokenization key ring (`transform/tokenization/keys/ccn-tokenization`, `/rotate`, `/config`, `/trim`), and confirm an older token still decodes within `min_decryption_version`.
9. Show least privilege: the app token cannot read `transform/role/payments` or list transformations.
10. Run `bash ../../verify.sh` from `examples/basic/` for read-only verification.

## Verification

From `secrets/enterprise/transform/examples/basic`, run [`../../verify.sh`](verify.sh) (or `bash verify.sh` from the topic folder). It is read-only and never encodes or decodes data:

- prints `vault status` fields and checks the binary reports `+ent`;
- checks the `transform/` mount exists, is type `transform`, and has the expected default and max lease TTLs via `vault read sys/mounts/transform/tune`;
- reads the `payments` role and checks its `transformations` list contains all four expected names;
- reads each transformation via `vault read transform/transformation/<name>` and checks its `type` (`fpe`, `fpe`, `masking`, `tokenization`), `allowed_roles`, and for FPE that the algorithm reported is `ff1` (version-dependent field name is read tolerantly);
- reads the `acct-number` template and lists `transform/transformation` to confirm membership;
- reads the tokenization key ring metadata (`latest_version`, `min_decryption_version`, `min_available_version`, `auto_rotate_period`) — metadata only, no ciphertext;
- uses `vault token capabilities` to report whether the current token can encode/decode through `payments` and whether it can administer roles.

Manual checks that complement the script: `vault list transform/role`, `vault list transform/template`, `vault read transform/template/acct-number`.

## Rotation and revocation

Full procedures are in [rotate-revoke.md](rotate-revoke.md). Highlights:

- **Tokenization keys:** `vault write transform/tokenization/keys/ccn-tokenization/rotate` creates a new key version; `vault write transform/tokenization/keys/ccn-tokenization/config min_decryption_version=N auto_rotate_period=720h` controls decryption of old versions and automatic rotation; `.../trim min_available_version=N` permanently forgets lower versions (irreversible). Tokens issued under a version below `min_decryption_version` stop decoding.
- **FPE key material:** rotate by creating a new transformation (for example `ccn-fpe-v2` with a new `tweak_source=internal` tweak), adding it to the role, and re-encoding data after decoding with the old one, or by using `transform/rewrap/payments` with `decode_transformation=ccn-fpe` and `transformation=ccn-fpe-v2` to migrate ciphertext in place. Imported keys have their own import/`import_version` endpoints.
- **Leases:** Transform issues none; nothing to revoke in `sys/leases`. Revoke the application token with `vault token revoke -accessor <ACCESSOR>` instead.
- **Deletion order:** delete the role, then transformations, then custom templates (built-ins cannot be deleted). Delete ACL policies after all tokens using them are revoked. Disable the whole engine with `vault secrets disable transform/` (destroys all keys, tokenization mappings, templates, and transformations in the mount — irreversible).
- **Tokenization snapshots:** for backup or migration of tokenization state, the API exposes snapshot/restore endpoints under the tokenization transformation path; plan this before disabling or trimming.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault secrets enable transform` fails with a license error | Cluster is not Vault Enterprise, or the license lacks the ADP Transform module | Check `vault version` for `+ent` and `sys/license/status` for the Transform/ADP feature; use a licensed cluster or HCP Vault Dedicated. |
| Encode returns `400` "unknown transformation" or permission denied on the transformation | The role's `transformations` list does not include the requested transformation, or the transformation's `allowed_roles` does not include the role | Read `transform/role/<role>` and `transform/transformation/<name>`; update the role or transformation so both reference each other. |
| Encode with a custom template returns a template/format error | Input does not match the template's regex `pattern`, or the captured length/alphabet violates FF1 limits (at least 2 characters, alphabet size raised to length at least 1,000,000) | Check `vault read transform/template/<name>` and test the input against the regex; widen the alphabet or capture more characters. |
| Decode fails for an FPE value | `tweak_source=supplied` and no/wrong `tweak`, or `tweak_source=generated` and the stored tweak was not presented, or the value was encoded with a different transformation | Present the exact `tweak` (base64) and `transformation` used at encode time. For `internal` tweaks this cannot happen unless the transformation was recreated. |
| Decode fails for a masked value | Masking is one-way by design | Nothing to fix; masked values are not reversible. Encode a fresh value if needed. |
| Tokenized value fails to decode | Token expired past `max_ttl` (for example 720h), mapping was trimmed (`min_available_version` raised above its key version), or the token string was altered | Treat expiration/trim as designed data loss; re-encode the source value. Check `vault read transform/tokenization/keys/<name>`. |
| `decode` with a decode format fails | The transformation's template has no `decode_formats` entry with that name, or the path was called without the ACL grant for `transform/decode/<role>/*` | Add the format to the template (`decode_formats`) and ensure the policy grants `transform/decode/<role>/*`. |
| `auto_rotate_period` rejected | Value is below `1h` and not `"0"` | Use `"0"` to disable or a duration of at least `1h` (for example `720h`). |
| Cannot delete a transformation or template | Transformation is still listed in a role; template is still used by a transformation; alphabet is still used by a template | Delete or update the dependent role/transformation first, then retry. Built-in resources cannot be deleted at all. |
| 403 on `transform/encode/payments` | Token lacks the `payments-app` policy, or the path was mistyped (for example `transform/encode/ccn-fpe`) | Encode paths take the **role** name, not the transformation name; the transformation is passed in the request body. Confirm with `vault token capabilities transform/encode/payments`. |
| After disabling the mount, tokens stop decoding | `vault secrets disable transform/` destroys keys and tokenization mappings | Data encrypted under the disabled mount is unrecoverable; restore from a tokenization snapshot only if one was taken, otherwise re-encode from the source system. |

## Security notes

- **Least privilege is the role path.** Applications should get a policy with `update` on `transform/encode/<role>` and `transform/decode/<role>` only (as in `policies/payments-app.hcl`). They never need read access to transformations, templates, or keys.
- **Roles are the boundary.** List every transformation in exactly the roles that need it, and set `allowed_roles` on the transformation too. Anyone able to call a role can encode/decode with every transformation the role lists.
- **Tweak policy choice.** `supplied` tweaks give deterministic encryption per tweak (useful for lookup-style equality) but require the app to manage the tweak like a key. `internal` tweaks simplify the app and make identical inputs produce identical outputs (equality leakage). `generated` tweaks avoid equality leakage at the cost of storing a tweak per value.
- **Masking is not deletion.** Masked values are not reversible, but the unmasked value was sent to Vault and may appear in application logs or audit request payloads; enable audit devices with parameter logging off if plaintext must not be recorded.
- **Tokenization stores a mapping.** `max_ttl` bounds how long a token can be redeemed; `builtin/internal` keeps the mapping inside Vault's storage. Use a short `max_ttl` for data with limited retention, and prefer an external store only when shared state across clusters is genuinely required.
- **Trimming is irreversible.** `transform/tokenization/keys/<name>/trim` permanently forgets versions below `min_available_version`; tokens on those versions can never be decoded again. Trim only after `min_decryption_version` is above the version you are discarding and after confirming no live tokens depend on it.
- **Key rotation does not re-encrypt existing data.** For FPE, old ciphertext stays decryptable with the old transformation; plan re-encoding or `rewrap` migration explicitly. For tokenization, `min_decryption_version` controls which versions still decode.
- **FF3-1 is deprecated** as of Vault 2.2.0. Use FF1 for new transformations and migrate old ciphertexts with `rewrap`.
- **Protect operator access.** `transform-admin` can change `allowed_roles`, delete transformations, and rotate keys. Treat it as break-glass and issue short-TTL tokens.
- **Audit.** Enable an audit device so encode/decode calls and key operations are recorded. Note that request/response bodies for encode contain sensitive values; review audit device configuration accordingly.

## Related

- [Example walkthrough](examples/basic/README.md)
- [Verification script](verify.sh)
- [Rotation and revocation](rotate-revoke.md)
- [KMIP secrets engine](../kmip/README.md) — the other Vault Enterprise ADP secrets engine for cryptographic key operations over the KMIP protocol.
- [Transit secrets engine](../../../secrets/transit/README.md) — general encryption-as-a-service for arbitrary payloads (not format-preserving).
- [KV secrets engine](../../../secrets/kv/README.md) — where applications often store the tokenized values.
- [PKI secrets engine](../../../secrets/pki/README.md) — certificates and keys, not data transformation.
- [Vault core basics](../../../vault-core/README.md) — tokens, policies, and leases.
- [Token auth methods](../../../auth/token/README.md) — minting the short-lived application token.
- [Audit devices](../../../operations/audit/README.md) — recording encode/decode and key operations.
- [Sentinel](../../../operations/enterprise/sentinel/README.md) — policy-as-code guardrails you can layer on transform paths.
- [Vault Agent](../../../integrations/vault-agent/README.md) — delivering short-lived tokens to applications.
- [Use cases](../../../use-cases/README.md) — where data transformation fits in larger designs.
