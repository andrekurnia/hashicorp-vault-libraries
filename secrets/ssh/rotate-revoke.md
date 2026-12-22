# SSH secrets engine — rotation and revocation

**Every command below is destructive by design.** Run them deliberately against the intended Vault target, confirm `VAULT_ADDR` and `VAULT_TOKEN` first, and remember that rotating the CA or deleting a role on the dev server does not touch any real host — host-side trust files must be updated separately.

```bash
# Check where you are pointing before running anything destructive.
echo "$VAULT_ADDR"
vault status
```

Relative paths such as `@config/role-linux-admins.json` are relative to this `secrets/ssh/` folder.

## 1. Rotate credentials and keys

### Rotate the SSH CA key pair (CA mode)

```bash
# Generates a new CA key pair on the ssh-client-signer mount and returns the
# new PUBLIC key. The private key stays inside Vault.
vault write ssh-client-signer/config/ca generate_signing_key=true

# Re-export the new public key for hosts.
vault read -field=public_key ssh-client-signer/config/ca > /tmp/trusted-user-ca-keys.pem
```

Then distribute `/tmp/trusted-user-ca-keys.pem` to `/etc/ssh/trusted-user-ca-keys.pem` on every host and reload `sshd`. As soon as a host stops trusting the old CA public key, every certificate the old CA signed is rejected there — including certificates that have not yet expired. Certificates are not Vault leases, so this is the immediate revocation lever.

### Rotate role restrictions

```bash
# CA mode: re-apply the role payload after tightening allowed_users, extensions or TTLs.
vault write ssh-client-signer/roles/linux-admins @config/role-linux-admins.json

# OTP mode: re-apply with a tighter cidr_list or shorter TTLs.
vault write ssh-otp/roles/linux-otp key_type=otp \
  default_user="<LINUX_USER>" allowed_users="<LINUX_USER>" \
  cidr_list="<TARGET_CIDR>" port=22 ttl=5m max_ttl=15m
```

Existing certificates keep their embedded TTL until they expire; revoking outstanding OTP leases (below) cuts unused OTPs immediately.

### Rotate the host-side OTP verification secrets

```bash
# Reference — run on the target host, not against Vault.
# Re-copy the Vault TLS CA and re-run the helper's self-check after any change.
vault-ssh-helper -verify-only -config=/etc/vault-ssh-helper.d/config.hcl
```

If the helper's TLS CA or `allowed_roles` changes, update `/etc/vault-ssh-helper.d/config.hcl` and the `vault.crt` file, then re-run the check above.

## 2. Revoke leases

OTP credentials are leases; signed certificates are not.

```bash
# List OTP leases without printing OTP values.
vault list sys/leases/lookup/ssh-otp/creds/linux-otp 2>/dev/null || true

# Revoke one OTP lease (the lease ID is returned alongside the OTP).
vault lease revoke "<LEASE_ID>"

# Revoke every unused OTP issued by the linux-otp role.
vault lease revoke -prefix ssh-otp/creds/linux-otp
```

Signed certificates issued via `ssh-client-signer/sign/<role>` are returned once and not stored by Vault; they cannot be revoked individually. Use short TTLs and CA rotation instead.

## 3. Revoke tokens

```bash
# Revoke the scoped tokens issued in the walkthrough, by value or by accessor.
vault token revoke "$SIGNER_TOKEN"
vault token revoke "$OTP_TOKEN"
vault token revoke -accessor "<TOKEN_ACCESSOR>"
```

Revoking a token also revokes the leases it created, so revoking `$OTP_TOKEN` invalidates any unused OTP it requested.

## 4. Remove roles, mounts and policies

```bash
# Delete the roles (stops new certificates and OTPs for them).
vault delete ssh-client-signer/roles/linux-admins
vault delete ssh-otp/roles/linux-otp

# Disabling the mounts removes the CA key pair, role configs and remaining leases.
vault secrets disable ssh-client-signer/
vault secrets disable ssh-otp/

# Delete the application policies.
vault policy delete ssh-client-signer-app ssh-otp-app

# Remove local walkthrough artefacts (tokens, exported CA public key, demo key, OTP file).
rm -f /tmp/ssh-signer-token /tmp/ssh-otp-token /tmp/ssh-otp.txt \
      /tmp/trusted-user-ca-keys.pem /tmp/vault-ssh-demo-key /tmp/vault-ssh-demo-key.pub \
      /tmp/vault-ssh-demo-key-cert.pub
```

On real hosts, also remove `TrustedUserCAKeys` (CA mode) or the PAM/helper configuration (OTP mode) if the mounts are being retired.

## 5. Verify removal

```bash
# Both mounts should be gone.
vault secrets list | grep -c '^ssh-client-signer/' || true   # expect 0
vault secrets list | grep -c '^ssh-otp/' || true             # expect 0

# Both policies should no longer be listed.
vault policy list | grep -c '^ssh-client-signer-app$' || true   # expect 0
vault policy list | grep -c '^ssh-otp-app$' || true             # expect 0

# The scoped tokens should be invalid.
vault token lookup "$SIGNER_TOKEN" 2>&1 || true   # expect "Code: 403 ... invalid token"
vault token lookup "$OTP_TOKEN" 2>&1 || true      # expect "Code: 403 ... invalid token"
```

Expected results: zero matches for both mounts and both policies, and a 403 / "invalid token" error for the scoped tokens. Any remaining entry means a step above was skipped or ran against a different `VAULT_ADDR`.
