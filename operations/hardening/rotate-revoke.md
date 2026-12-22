# hardening — rotation and revocation

Rotation and downgrade-free revocation for everything the hardening baseline introduces: the
auditor token, the TLS certificate, unseal material, audit devices and the policy itself.

All values are placeholders. Export `VAULT_ADDR` and a token with operator/root rights for the
administrative steps, and keep the auditor token only for the read-only checks.

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
export VAULT_TOKEN="<ROOT_OR_OPERATOR_TOKEN>"
```

Version assumption: Vault OSS 1.15+ (`tls_reload_interval` requires 1.14+).

## 1. Rotate the hardening-auditor token

```bash
# Revoke the old token by value when you still have it:
vault token revoke "<OLD_AUDITOR_TOKEN>"

# Or revoke by accessor when you only know the accessor
# (auth/token/accessors requires list + sudo, so use a root/operator token):
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<AUDITOR_ACCESSOR>"

# Re-issue a fresh short-lived auditor token.
vault token create \
  -policy=hardening-auditor \
  -ttl=20m \
  -display-name=hardening-auditor \
  -field=token > /tmp/hardening-auditor-token
```

Delete `/tmp/hardening-auditor-token` as soon as the posture run is finished; never leave a token
file on disk between audits.

## 2. Rotate the TLS certificate and key

1. Issue the renewed certificate and key from your CA for `<NODE_HOSTNAME>`.
2. Install both files atomically so Vault never reads a half-written key:

   ```bash
   sudo install -o root -g vault -m 0640 /path/to/new/vault.crt /etc/vault/tls/vault.crt.new
   sudo install -o root -g vault -m 0640 /path/to/new/vault.key /etc/vault/tls/vault.key.new
   sudo mv /etc/vault/tls/vault.crt.new /etc/vault/tls/vault.crt
   sudo mv /etc/vault/tls/vault.key.new /etc/vault/tls/vault.key
   ```

3. Reload the listener. `systemctl reload vault` sends SIGHUP, which re-reads certificate files;
   with `tls_reload_interval = "10m"` in `config/vault-hardened.hcl` Vault also picks up changed
   files on its own within that interval.

   ```bash
   sudo systemctl reload vault
   ```

4. Confirm the served certificate dates and chain (read-only, no secrets printed):

   ```bash
   openssl s_client -connect <VAULT_ADDR_HOST>:8200 -servername <NODE_HOSTNAME> </dev/null 2>/dev/null \
     | openssl x509 -noout -subject -dates -issuer
   vault status
   ```

If the private key was exposed, treat it as a compromise: revoke the old certificate at the CA,
issue a new key pair (do not reuse the key), and rotate the Raft peer certificates at the same
time so cluster traffic is covered as well.

## 3. Rotate unseal material and root access

- **Unseal keys (Shamir):** `vault operator rekey` starts an interactive rekey; collect the
  required threshold of current shares plus the new shares. Existing shares stop working once the
  rekey completes. Follow [`../rekey/README.md`](../rekey/README.md).
- **Auto-unseal recovery keys:** `vault operator rekey -target=recovery-key` (or
  `vault operator rekey -init -rekey-recovery-key` to start it non-interactively). Same folder.
- **Root token:** prefer `vault operator generate-root` on demand over a stored root token, and
  revoke the generated token when the task is done. See [`../rekey/README.md`](../rekey/README.md)
  and [`../runbooks/config/runbooks/lost-keys.md`](../runbooks/config/runbooks/lost-keys.md).

## 4. Rotate audit devices without losing coverage

Never disable your only device. Add the replacement first, confirm it records, then remove the
old one (listing and enabling/disabling audit devices are root-protected and need `sudo`):

```bash
vault audit enable file file_path=/var/log/vault/audit-new.log
vault audit list
vault audit disable file/
vault audit list
```

## 5. Re-run the checks

```bash
vault policy write hardening-auditor ./policies/hardening-auditor.hcl
export VAULT_TOKEN="$(cat /tmp/hardening-auditor-token)"
bash config/check-posture.sh
bash verify.sh
```

Both scripts are read-only. With the renewed certificate, `https://` addressing and at least two
audit devices, `config/check-posture.sh` should print `[FAIL]` only for controls that genuinely
still need work (host-side rows are printed as a reminder, not as failures).

## 6. Revoke and remove what the dev walkthrough created

If you ran [`examples/basic/README.md`](examples/basic/README.md) against a dev server, do this
with the root token before stopping the server:

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
vault audit disable file/
vault audit disable file2/
vault token revoke "<AUDITOR_TOKEN>"
vault policy delete hardening-auditor
rm -f /tmp/hardening-auditor-token /tmp/vault-dev-audit-1.log /tmp/vault-dev-audit-2.log
unset VAULT_TOKEN VAULT_ADDR
```

Then stop the dev server with `Ctrl+C`. The dev server is **in-memory, local development only** —
stopping it discards everything, so no further cleanup is needed.

## 7. Confirm nothing is left behind

- `vault token lookup -accessor "<AUDITOR_ACCESSOR>"` returns an error (the token no longer
  resolves).
- `vault policy list` no longer contains `hardening-auditor` if the engagement is over; in a real
  deployment the policy stays and lives in version control alongside `policies/hardening-auditor.hcl`.
- No `/tmp/hardening-auditor-token` file remains.
- `openssl s_client` shows the new certificate's `notAfter` date, and `vault status` reports the
  cluster as initialized and unsealed.
