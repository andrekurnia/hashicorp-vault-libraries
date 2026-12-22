# TOTP secrets engine — server-side TOTP enrollment, code generation and validation

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ (the `totp` secrets engine is bundled with Vault in every supported release)

## What it is

The `totp` secrets engine stores time-based one-time password (TOTP, RFC 6238) keys inside Vault and exposes three operations on them:

| Operation | Endpoint | Capability | What the caller gets |
| --- | --- | --- | --- |
| Enroll (generate or import) a key | `POST totp/keys/<name>` | `create` / `update` | **At creation only:** the QR code (`barcode`, base64 PNG) and the `otpauth://` URL (`url`) |
| Read key metadata | `GET totp/keys/<name>` | `read` | `issuer`, `account_name`, `period`, `algorithm`, `digits` — never the seed, barcode or URL |
| Generate the current code | `GET totp/code/<name>` | `read` | The current TOTP `code` |
| Validate a submitted code | `POST totp/code/<name>` | `update` | `{ "valid": true \| false }` |

The point is that the **shared seed lives only in Vault**. Authenticator apps hold a copy after scanning the QR at enrollment, but application servers no longer need to store TOTP secrets to verify codes: they ask Vault to validate, or ask Vault for the current code.

Key parameters (all set per key): `generate`, `exported`, `key_size`, `url` or `key` (for imports), `issuer`, `account_name`, `period` (default 30s), `algorithm` (`SHA1`, `SHA256`, `SHA512`), `digits` (6 or 8), `skew` (0 or 1, default 1), `qr_size`.

## When to use it / When NOT to use it

**Use it when**

- Multiple services must verify the same TOTP code (for example a login service and a step-up verification service) and you do not want to copy the seed to each of them.
- You want a single lifecycle for enrollment, rotation and deletion of TOTP factors, with Vault audit logs covering enrollments and validations.
- You want Vault to hold the seed so that a compromised application database does not reveal TOTP secrets.

**Do not use it when**

- You need a phishing-resistant or hardware-backed second factor. TOTP codes can be relayed in real time; prefer WebAuthn/passkeys or push-based factors where available. TOTP is a possession factor, not a primary credential.
- You need machine-to-machine credentials — that is what auth methods and dynamic secrets engines are for.
- You expect Vault to enforce attempt limits for you. Vault validates a code, but brute-force protection (attempt counting, lockout, alerting) belongs in the calling application; a 6-digit code with `skew` 1 leaves a small window, so rate-limit validation calls.
- The client cannot reach Vault at verification time; offline verification requires the seed on the client, which defeats the purpose.

## How it works

```
 ENROLLMENT (once per user/key)
 operator/portal ──► POST totp/keys/alice-totp   policy totp-enrollment-admin
                     generate=true issuer=... account_name=... period=30 algorithm=SHA1 digits=6
                       │
                       ▼
                     Vault stores the seed; response carries barcode (base64 PNG) + url
                       │
                     operator shows QR once ──► user scans it with an authenticator app

 LATER READS return metadata only (issuer, account_name, period, algorithm, digits)

 VERIFICATION (every login / step-up)
 user ──► authenticator app shows 6-digit code ──► application
 application ──► POST totp/code/alice-totp code=<CODE>   policy totp-code-reader (update)
                       │
                       ▼
                 Vault checks the code against the stored seed (skew ±1 window) ──► { "valid": true | false }

 GENERATION (optional)
 application ──► GET totp/code/alice-totp   policy totp-code-reader (read) ──► current code
```

Two facts drive the design:

- **The barcode and otpauth URL exist only in the create/update response.** A later `GET totp/keys/<name>` returns metadata only. Capture the QR code (or URL) when you enroll; if you lose it, delete the key and enroll again with a fresh seed.
- **Each `totp/keys/<name>` write with `generate=true` creates a new seed.** Re-running the enrollment command invalidates the QR code the user already scanned.

## Prerequisites

- Vault OSS 1.15+; `vault` CLI on `PATH`; `jq` optional.
- A `base64` utility to decode the QR image (`base64 -d`), present in Git Bash, macOS and Linux.
- A throwaway `vault server -dev` instance is enough for the **entire** walkthrough: enrollment, metadata reads, code generation and validation all run inside Vault. No external service is contacted.
- Optional: an authenticator app to scan `/tmp/alice-totp.png` and compare its codes with Vault's.
- No authenticator app is required to validate a code with Vault: the walkthrough asks Vault for the current code and feeds it back to the validation endpoint.

## Step-by-step walkthrough

Full copy-paste steps are in [`examples/basic/README.md`](examples/basic/README.md). In summary, from the repository root:

```bash
# 1. Policies: enrollment/admin (totp/keys/<name>) and code use (totp/code/<name>)
vault policy write totp-enrollment-admin secrets/totp/policies/totp-enrollment-admin.hcl
vault policy write totp-code-reader secrets/totp/policies/totp-code-reader.hcl

# 2. Enable the engine with explicit mount TTL bounds
vault secrets enable -path=totp -default-lease-ttl=1h -max-lease-ttl=24h totp

# 3. Enroll a generated key and capture the QR code at creation time
vault write -field=barcode totp/keys/alice-totp @secrets/totp/config/key-generate.json | base64 -d > /tmp/alice-totp.png

# 4. Read metadata (no seed, no barcode) and validate a code
vault read totp/keys/alice-totp
CODE="$(vault read -field=code totp/code/alice-totp)"
vault write totp/code/alice-totp code="$CODE"
```

Files used:

- [`policies/totp-code-reader.hcl`](policies/totp-code-reader.hcl) — `read` + `update` on `totp/code/alice-totp` only.
- [`policies/totp-enrollment-admin.hcl`](policies/totp-enrollment-admin.hcl) — `create`, `read`, `update`, `delete` on `totp/keys/alice-totp` only.
- [`config/key-generate.json`](config/key-generate.json) — generated-key payload (`generate` true, `exported` true, `issuer`, `account_name`, `period` 30, `algorithm` SHA1, `digits` 6, `skew` 1, `qr_size` 200).
- [`config/key-import.json`](config/key-import.json) — import payload from an `otpauth://` URL with placeholders.

## Verification

[`verify.sh`](verify.sh) is strictly read-only: it checks the mount, both policies, key metadata and capability probes. It never calls `totp/code/<name>` (reading that endpoint prints a live code) and never prints a seed, barcode or URL:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash secrets/totp/verify.sh
```

Expected output shape:

```
== TOTP secrets engine mount ==
[OK] totp/ mount present
Path   Type   Accessor   Default TTL   Max TTL   ...
totp/  totp   totp_xxxx  1h            24h       ...
== Enrolled keys ==
[OK] totp/keys/alice-totp exists
  "account_name": "<ACCOUNT_EMAIL>",
  "algorithm": "SHA1",
  "digits": 6,
  "issuer": "<TOTP_ISSUER>",
  "period": 30
== Capability probes for current token ==
  totp/code/alice-totp         -> ...
  totp/keys/alice-totp         -> ...
All totp checks completed.
```

## Rotation and revocation

- **Rotate a key:** there is no rotate endpoint. Delete the key (`vault delete totp/keys/<name>`) and enroll again with `generate=true`; the new seed produces a new QR code and every previously enrolled authenticator entry for that key stops validating immediately.
- **Revoke a key:** `vault delete totp/keys/<name>` removes the seed; `totp/code/<name>` calls fail or stop validating for that key.
- **Revoke tokens:** `vault token revoke` on the enrollment and code-reader tokens.
- **Remove the mount:** `vault secrets disable totp/` removes all keys and metadata; `vault policy delete totp-code-reader totp-enrollment-admin`.
- The engine issues **no leases**; the only leases around it are tokens.

All destructive commands with expected results are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault read -field=barcode totp/keys/<name>` prints nothing | `barcode` and `url` are returned only by the create/update response; reads return metadata only | Capture them at enrollment (`-field=barcode ... \| base64 -d > qr.png`, or `-field=url > url.txt`). If lost, delete and re-enroll the key |
| A second `vault write` of the enrollment payload invalidated the user's QR code | Each `generate=true` write creates a new seed | Enroll once; distribute the QR captured from that response. Treat re-enrollment as an explicit rotation |
| Enrollment with `generate=true` fails: `issuer` / `account_name` required | Both fields are required when generating a key | Add `issuer` and `account_name` (see `config/key-generate.json`) |
| Import fails with base32 / key errors | `key` must be a base32 seed, or pass a complete `otpauth://` URL | Use `config/key-import.json` or `vault write totp/keys/<name> key="<BASE32_TOTP_SECRET>" issuer=... account_name=...` |
| `vault write totp/code/<name> code=<CODE>` returns `valid: false` for a code the app shows | Clock drift between Vault and the authenticator, or mismatched `period`/`algorithm`/`digits` | Sync clocks (NTP); `skew` defaults to 1 (accepts one period before/after). Confirm the key parameters match the app |
| `vault read -field=code totp/code/<name>` returns 403 | The token lacks `read` on `totp/code/<name>` | Grant `read` (and `update` for validation) via `policies/totp-code-reader.hcl` |
| `vault write totp/code/<name> ...` returns 403 | The token lacks `update` on the code path | Add `update` to the policy path |
| QR image file is not a valid PNG | The raw `barcode` field was saved without base64 decoding, or terminal line wrapping corrupted it | Pipe straight to `base64 -d > qr.png`; never copy the base64 through a terminal |
| Validation calls are slow or rate-limited | Every validation is a Vault round trip | Cache nothing secret; batch or rate-limit validations at the application layer and keep Vault latency low |

## Security notes

- **The seed is the shared secret.** Vault is the single holder for servers; the authenticator app holds a user-side copy. Never print, log or store the barcode, otpauth URL or seed — the enrollment step writes the QR code straight to a file.
- **Enrollment and verification are separate privileges.** `totp-enrollment-admin` can create/read metadata/delete keys but cannot read or validate codes; `totp-code-reader` can only read/validate codes for one key. A compromised application token cannot re-enroll a user's factor or delete keys.
- **Codes are short-lived but not phishing-resistant.** A 6-digit code with `period` 30s and `skew` 1 is valid for a small window; real-time relay is possible. Use TOTP as one factor alongside a primary credential, never as the only factor for high-value actions.
- **Rate-limit validation.** A 6-digit code space is small. Add attempt limits/lockout in the application and monitor failed validations in the audit trail.
- **Stronger choices exist.** `algorithm: SHA256`/`SHA512` and `digits: 8` are supported and supported by many authenticator apps; WebAuthn/passkeys are stronger where you can use them.
- **Audit trails.** Enable an audit device: enrollment requests and validation calls are recorded, with request values HMAC'd by default.
- **Read-only verification.** `verify.sh` never calls `totp/code/<name>` and never prints seed material.

## Related

- [`../identity/README.md`](../identity/README.md) — entities and groups to scope which key a user may enroll or use.
- [`../ssh/README.md`](../ssh/README.md) — one-time passwords for SSH, the same one-time-credential idea for host login.
- [`../../auth/userpass/README.md`](../../auth/userpass/README.md) — password login that a TOTP step can complement.
- [`../../use-cases/common/C1.10-totp-enrollment.md`](../../use-cases/common/C1.10-totp-enrollment.md) — end-to-end TOTP enrollment use case.
- [`../../vault-core/README.md`](../../vault-core/README.md) — policies, tokens and leases.
- [`../../use-cases/common/C1.11-audit-devices-file-and-second.md`](../../use-cases/common/C1.11-audit-devices-file-and-second.md) — audit devices that record enrollment and TOTP validation calls.
