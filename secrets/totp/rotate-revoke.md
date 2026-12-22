# TOTP secrets engine — rotation and revocation

**Every command below is destructive by design.** Run them deliberately against the intended Vault target and confirm `VAULT_ADDR` and `VAULT_TOKEN` first. Deleting a TOTP key invalidates the enrolled factor for every user of that key; announce re-enrollment before you do it.

```bash
# Check where you are pointing before running anything destructive.
echo "$VAULT_ADDR"
vault status
```

Relative paths such as `@config/key-generate.json` are relative to this `secrets/totp/` folder.

## 1. Rotate credentials and keys

### Rotate a TOTP key (delete and re-enroll)

There is no rotate endpoint for TOTP keys. Rotation means replacing the seed:

```bash
# 1. Delete the old key (its seed stops working immediately).
vault delete totp/keys/alice-totp

# 2. Enroll a fresh generated key and capture the NEW QR code at creation time.
vault write -field=barcode totp/keys/alice-totp @config/key-generate.json \
  | base64 -d > /tmp/alice-totp.png

# 3. Read back metadata to confirm the key exists (no seed is returned).
vault read totp/keys/alice-totp

# 4. Distribute the new QR code to the user; delete the local copy afterwards.
rm -f /tmp/alice-totp.png
```

Notes:

- Every `generate=true` write creates a new seed. Re-running the enrollment command is a rotation even if you did not delete first — the old QR code stops validating.
- For an imported key, re-import the new seed with `config/key-import.json` (or `key="<BASE32_TOTP_SECRET>"`) and remove the old entry from the user's authenticator.
- The barcode and otpauth URL exist only in the create response; if the QR file is lost, delete and re-enroll rather than trying to read it back.

### Rotate key parameters

To change `period`, `algorithm`, `digits` or `skew`, delete the key and enroll again with the new values in the payload (or re-import with an otpauth URL carrying them). Existing authenticator entries must be replaced with the new QR code.

### Rotate access tokens

```bash
vault token create -policy=totp-code-reader -ttl=10m -display-name=totp-code-reader -field=token
# ...then revoke the old token (see section 3).
```

## 2. Revoke leases

The TOTP secrets engine issues **no leases**: keys are configuration, and codes are computed on demand. There is nothing under `totp/` to revoke with `vault lease revoke`.

If you use the generic lease commands as part of an incident drill, they apply only to leases created by other engines on the same Vault instance:

```bash
# Inspect leases (no totp leases will appear).
vault list sys/leases/lookup/totp/keys 2>/dev/null || true

# Generic revoke patterns, for completeness.
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix "<MOUNT_PREFIX>"
```

To invalidate a TOTP factor, delete the key (section 4). To cut off an application's access immediately, revoke its token (section 3).

## 3. Revoke tokens

```bash
# Revoke the scoped tokens issued in the walkthrough, by value or by accessor.
vault token revoke "$ENROLLER_TOKEN"
vault token revoke "$CODE_TOKEN"
vault token revoke -accessor "<TOKEN_ACCESSOR>"
```

Revoking `$CODE_TOKEN` stops code generation and validation immediately; revoking `$ENROLLER_TOKEN` stops any further enrollment changes.

## 4. Remove keys, mount and policies

```bash
# Delete the enrolled keys (invalidates those factors immediately).
vault delete totp/keys/alice-totp
vault delete totp/keys/imported-totp

# Disabling the mount removes all remaining keys and metadata on it.
vault secrets disable totp/

# Delete the policies.
vault policy delete totp-code-reader totp-enrollment-admin

# Remove local walkthrough artefacts (tokens, QR image, any captured otpauth URL).
rm -f /tmp/totp-enroller-token /tmp/totp-code-token /tmp/alice-totp.png /tmp/alice-totp-url.txt
```

## 5. Verify removal

```bash
# The totp/ mount should be gone.
vault secrets list | grep -c '^totp/' || true               # expect 0

# The policies should no longer be listed.
vault policy list | grep -c '^totp-code-reader$' || true        # expect 0
vault policy list | grep -c '^totp-enrollment-admin$' || true   # expect 0

# The scoped tokens should be invalid.
vault token lookup "$ENROLLER_TOKEN" 2>&1 || true   # expect "Code: 403 ... invalid token"
vault token lookup "$CODE_TOKEN" 2>&1 || true       # expect "Code: 403 ... invalid token"
```

Expected results: zero matches for the mount and both policies, and a 403 / "invalid token" error for the scoped tokens. Any remaining entry means a step above was skipped or ran against a different `VAULT_ADDR`. Outside Vault, tell enrolled users to remove the old entry from their authenticator apps.
