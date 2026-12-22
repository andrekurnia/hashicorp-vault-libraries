# TOTP secrets engine — basic walkthrough

Enable the `totp` secrets engine on a throwaway Vault server, enroll one generated TOTP key, capture its QR code at creation time, read back only the non-secret metadata, and then generate and validate a live code through a narrowly scoped code-reader token. Everything runs locally; no external service is contacted.

> **In-memory, local development only.** This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`). Its storage, unseal key and root token live in RAM and vanish when you stop the process. Never point these steps at a shared or production cluster.

## Prerequisites

- Vault CLI 1.15+ on `PATH` (`vault version`).
- `base64` to decode the QR image (`base64 -d`); present in Git Bash, macOS and Linux.
- A POSIX shell (Git Bash on Windows works).
- `jq` is optional; the commands below use plain `grep`/`awk`.
- Optional: an authenticator app to scan `/tmp/alice-totp.png` and compare the codes it shows with Vault's.

## Step 0 — Prepare two terminals

```bash
# From the repository root
cd secrets/totp/examples/basic
unset VAULT_ADDR VAULT_TOKEN
```

## Step 1 — Start a throwaway Vault server (Terminal 1)

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
# Storage, unseal key and root token live in RAM and disappear on Ctrl+C.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Leave Terminal 1 running. It prints an `Unseal Key` and a `Root Token`.

## Step 2 — Point the CLI at the dev server (Terminal 2)

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"   # the root token printed by the dev server
vault status
```

`vault status` should report `Initialized true`, `Sealed false`.

## Step 3 — Write the two policies

```bash
vault policy write totp-enrollment-admin ../../policies/totp-enrollment-admin.hcl
vault policy write totp-code-reader ../../policies/totp-code-reader.hcl
vault policy list
```

- `totp-enrollment-admin`: `create`, `read`, `update`, `delete` on `totp/keys/alice-totp` only.
- `totp-code-reader`: `read` + `update` on `totp/code/alice-totp` only.

Enrollment and code use are separate privileges on purpose: the application that validates logins can never re-enroll or delete a user's key.

## Step 4 — Enable the TOTP engine with explicit TTLs

```bash
vault secrets enable -path=totp -default-lease-ttl=1h -max-lease-ttl=24h totp
vault secrets list -detailed | awk 'NR==1 || /^totp\//'
```

The engine issues no leases itself; the mount TTLs are set explicitly so the mount is tuned like any other, and any tokens touching it keep their own short TTLs.

## Step 5 — Enroll a generated key and capture the QR code

```bash
vault token create \
  -policy=totp-enrollment-admin \
  -ttl=10m \
  -display-name=totp-enrollment-admin \
  -field=token > /tmp/totp-enroller-token
ENROLLER_TOKEN="$(cat /tmp/totp-enroller-token)"

VAULT_TOKEN="$ENROLLER_TOKEN" vault token capabilities totp/keys/alice-totp
VAULT_TOKEN="$ENROLLER_TOKEN" vault token capabilities totp/code/alice-totp
```

Expected: `[create delete read update]` (the four granted capabilities), then `deny` — the enroller cannot read or validate codes.

Now create the key. **Run this create command exactly once**: each `generate=true` write creates a new seed and invalidates any QR code already scanned.

```bash
VAULT_TOKEN="$ENROLLER_TOKEN" vault write -field=barcode totp/keys/alice-totp \
  @../../config/key-generate.json | base64 -d > /tmp/alice-totp.png
chmod 600 /tmp/alice-totp.png
test -s /tmp/alice-totp.png && echo "[OK] QR code written to /tmp/alice-totp.png (not displayed)"
```

The payload in `../../config/key-generate.json` sets `generate` true, `exported` true, `issuer` `<TOTP_ISSUER>`, `account_name` `<ACCOUNT_EMAIL>`, `period` 30, `algorithm` `SHA1`, `digits` 6, `skew` 1 and `qr_size` 200.

The `barcode` (base64 PNG) and `url` (otpauth URL) are returned **only in the create response**. If you also want the otpauth URL, do not re-run the write; delete the key and enroll once more capturing `-field=url > /tmp/alice-totp-url.txt` instead, and treat that file as a secret.

## Step 6 — Confirm that reads return metadata only

```bash
VAULT_TOKEN="$ENROLLER_TOKEN" vault read totp/keys/alice-totp
```

Expected fields: `issuer`, `account_name`, `period`, `algorithm`, `digits`. There is no seed, no `barcode` and no `url` in the response — reading the key after enrollment cannot leak the QR code.

## Step 7 — Generate and validate a code with the code-reader token

```bash
vault token create \
  -policy=totp-code-reader \
  -ttl=10m \
  -display-name=totp-code-reader \
  -field=token > /tmp/totp-code-token
CODE_TOKEN="$(cat /tmp/totp-code-token)"

VAULT_TOKEN="$CODE_TOKEN" vault token capabilities totp/code/alice-totp
VAULT_TOKEN="$CODE_TOKEN" vault token capabilities totp/keys/alice-totp
```

Expected: `[read update]`, then `deny` — the code reader cannot view metadata, re-enroll or delete the key.

```bash
# Read the current code into a shell variable (never echoed), then ask Vault to validate it.
CODE="$(VAULT_TOKEN="$CODE_TOKEN" vault read -field=code totp/code/alice-totp)"
VAULT_TOKEN="$CODE_TOKEN" vault write totp/code/alice-totp code="$CODE"
```

Expected output: a small table with `valid  true`. Because the key was enrolled with `skew: 1`, a code is accepted in the current 30-second window and the windows immediately before and after, so the gap between reading and validating cannot make it fail.

A wrong code is rejected; the chance that a random value equals the live code is about one in a million:

```bash
VAULT_TOKEN="$CODE_TOKEN" vault write totp/code/alice-totp code="000000"
```

Expected output: `valid  false`.

If you scanned `/tmp/alice-totp.png` with an authenticator app, the code the app shows in the same 30-second window matches the code Vault generated.

## Step 8 — Optional: import an existing key instead of generating one

Only if you already have a TOTP seed you want Vault to hold. Replace the placeholders first; the seed itself is a secret. These commands are optional and not needed for the rest of the walkthrough.

```bash
# Option A — otpauth URL (see ../../config/key-import.json for the same payload as JSON)
vault write totp/keys/imported-totp @../../config/key-import.json

# Option B — base32 seed directly
vault write totp/keys/imported-totp \
  key="<BASE32_TOTP_SECRET>" \
  issuer="<TOTP_ISSUER>" \
  account_name="<ACCOUNT_EMAIL>" \
  period=30 algorithm=SHA1 digits=6
```

An imported key has the same metadata-only reads and the same `totp/code/<name>` behavior. Codes generated for it match whatever authenticator already holds that seed.

## Step 9 — Verify

Run the read-only verification script. It checks the mount, both policies, the enrolled key's metadata and capability probes. It never calls `totp/code/<name>` (which would print a live code) and never prints seeds or barcodes:

```bash
bash ../../verify.sh
```

Every check should print `[OK]` (or `[INFO]` for a key you have not enrolled yet), and the script ends with `All totp checks completed.` Full expectations are in the Verification section of [`../../README.md`](../../README.md).

## Step 10 — Rotate, revoke and tear down

Rotation (delete and re-enroll), token revocation and full teardown are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a quick cleanup after this walkthrough:

```bash
vault token revoke "$ENROLLER_TOKEN"
vault token revoke "$CODE_TOKEN"
rm -f /tmp/totp-enroller-token /tmp/totp-code-token /tmp/alice-totp.png /tmp/alice-totp-url.txt
vault delete totp/keys/alice-totp
vault secrets disable totp/
vault policy delete totp-code-reader totp-enrollment-admin
```

Then press `Ctrl+C` in Terminal 1 to discard the in-memory dev server.

## What just happened (why it is designed this way)

- **The seed never leaves Vault after enrollment.** Reads return metadata only; the QR code exists only in the create response. Applications call `totp/code/<name>` instead of storing TOTP secrets, so an application database compromise does not expose the shared seed.
- **Enrollment and validation are separate grants.** The enroller token touches only `totp/keys/alice-totp`; the code token touches only `totp/code/alice-totp`. Neither can do the other's job, and neither can touch any other key.
- **Enrollment is a one-shot secret hand-off.** The QR code is written straight to a file, never echoed. Re-running `generate=true` creates a new seed, which is why re-enrollment is treated as rotation.
- **Codes are cheap to verify and short-lived.** Validation is a Vault round trip that returns only `valid: true/false`; the code itself is valid for a 30-second window with `skew: 1` to absorb clock drift. Rate-limiting attempts in the application is still required — a 6-digit code space is small.
- **No leases to forget.** The engine issues no leases; the only expiring things are the 10m tokens, so the blast radius of a leaked token is one key's enrollment or one key's code path for ten minutes.
- **Stronger options are one field away.** `algorithm: SHA256` and `digits: 8` are supported in the same payload when your authenticator fleet supports them.
