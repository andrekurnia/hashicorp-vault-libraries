# Active Directory (AD) secrets engine — rotation and revocation

**Every command below is destructive by design.** Run them deliberately against the intended Vault target, confirm `VAULT_ADDR` and `VAULT_TOKEN` first, and remember that commands under "provider-configured" notes talk to Active Directory and only make sense against the non-production domain configured in `ad/config`.

```bash
# Check where you are pointing before running anything destructive.
echo "$VAULT_ADDR"
vault status
```

Relative paths such as `@config/ad-config.json` are relative to this `secrets/ad/` folder.

## 1. Rotate credentials and keys

### Rotate a managed service account's password (the workload credential)

Passwords rotate lazily when the role/config `ttl` has passed and the next `ad/creds/<role>` read arrives. To rotate immediately:

```bash
# Force a rotation of the svc-billing account's password in Active Directory.
vault write -f ad/rotate-role/svc-billing
```

- Returns `204` (empty body), or `200` with a warning if a rotation for that role is already in progress.
- The next `ad/creds/svc-billing` read returns the new password as `current_password`, with the previous value as `last_password` for cut-over.
- Shorten the rotation window by re-applying the role with a smaller `ttl` (bounded by the engine `max_ttl`):

```bash
vault write ad/roles/svc-billing @config/role-svc-billing.json
```

### Rotate the bind account's password (the root credential)

```bash
# Rotate the bindpass to a new one known only to Vault.
vault write -f ad/rotate-root
```

Read the official API docs' risks before using this in a real domain:

- **Risk 1 — the rotated credential can become unknown.** The password is rotated in Active Directory, but Vault may not be able to store the new value, so the bind account's password can end up unknown to everyone. Always keep a separate break-glass account that can reset the bind account's password and rewrite `ad/config`.
- **Risk 2 — an ambiguous `binddn` breaks rotation.** If `binddn` matches more than one AD object, rotation fails. Make `binddn` a full distinguished name that identifies exactly one object, for example `CN=<AD_BIND_ACCOUNT>,OU=ServiceAccounts,DC=example,DC=com`.
- Returns `204`, or `200` with a warning if a root rotation is already in progress.

Recovery if the bind credential is lost: use the break-glass account to reset the bind account's password in AD, then rewrite the config with the new value:

```bash
# Only after resetting the bind account password out of band.
vault write ad/config @config/ad-config.json
```

### Rotate the bind account by hand (planned credential change)

```bash
# Change the password in AD first, update the placeholder in config/ad-config.json,
# then push the new binddn/bindpass. Existing roles keep working.
vault write ad/config @config/ad-config.json
```

## 2. Revoke leases

`ad/creds/<role>` returns the managed password itself rather than a fresh per-request credential, so revoking leases is **not** how you rotate an exposed password.

```bash
# List leases issued under the role without printing any password.
vault list sys/leases/lookup/ad/creds/svc-billing 2>/dev/null || true

# Revoke a single lease (the lease ID is returned alongside the response).
vault lease revoke "<LEASE_ID>"

# Revoke every lease issued by the svc-billing role.
vault lease revoke -prefix ad/creds/svc-billing
```

- Effect of revoking an `ad/creds` lease: Vault drops the lease record. The password in Active Directory is unchanged, so an exposed password stays valid until you run `vault write -f ad/rotate-role/svc-billing` or the TTL elapses and the next read rotates it. **Use `rotate-role` to cut off an exposed password.**
- Library sets (`ad/library/:set_name/check-out`) are different: their check-out responses are leases, and revoking (or letting expire) a check-out lease releases the account back to the set so another caller can borrow it.

## 3. Revoke tokens

```bash
# Revoke the application token issued in the walkthrough by value or by accessor.
vault token revoke "$APP_TOKEN"
# or, without holding the token value:
vault token revoke -accessor "<TOKEN_ACCESSOR>"
```

Revoking the token stops further `ad/creds` reads immediately; it does not change the AD password that was already handed out — rotate the role for that.

## 4. Remove roles, library sets, mount and policy

```bash
# Delete the role definition (stops new credentials for it; the AD account itself is untouched).
vault delete ad/roles/svc-billing

# Optional: delete a library set if you created one.
vault delete ad/library/billing

# Disabling the mount removes ad/config, roles, library sets and any remaining leases.
vault secrets disable ad/

# Delete the application policy.
vault policy delete ad-creds-app

# Remove the local token file from the walkthrough.
rm -f /tmp/ad-app-token
```

Outside Vault, when you are done with a sandbox domain, also reset the passwords of the service accounts Vault managed (they remain valid AD accounts) and disable or delete the bind account.

## 5. Verify removal

```bash
# The ad/ mount should be gone.
vault secrets list | grep -c '^ad/' || true          # expect 0

# The policy should no longer be listed.
vault policy list | grep -c '^ad-creds-app$' || true  # expect 0

# The application token should be invalid.
vault token lookup "$APP_TOKEN" 2>&1 || true          # expect "Code: 403 ... invalid token"
```

Expected results: zero matches for the mount and policy, and a 403 / "invalid token" error for the application token. Any remaining entry means a step above was skipped or ran against a different `VAULT_ADDR`.
