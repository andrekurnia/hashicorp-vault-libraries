# audit — rotate, revoke and respond

Changing audit configuration needs a token with the audit-admin policy (`sudo` on `sys/audit`
and `sys/audit/*`). Token and lease revocation needs the usual operator grants. Log files
themselves are changed on the node's filesystem, not through Vault.

```bash
export VAULT_ADDR="https://<NODE_HOSTNAME>:8200"
export VAULT_TOKEN="$(cat /tmp/audit-admin-token)"
```

## 1. Rotate the log files

Only the **file** audit device is rotated by Vault; syslog and socket destinations rotate on
their side (journald/rsyslog, collector retention).

```bash
# On each node that serves requests. Rename first, then signal Vault.
sudo mv /var/log/vault/audit.log /var/log/vault/audit.log.$(date -u +%Y%m%dT%H%M%SZ)

# Systemd host: ExecReload sends SIGHUP to the Vault main process.
sudo systemctl reload vault
# Or directly, if you manage the process yourself (replace <VAULT_PID> with the server pid):
# sudo kill -HUP <VAULT_PID>

# Confirm the node recreated the active file with the configured mode.
sudo ls -l /var/log/vault/audit.log          # -rw------- vault vault

# Prove new requests reach the fresh file (then ship/archive the rotated file off-host).
vault read -format=json sys/seal-status > /dev/null
sudo tail -n 1 /var/log/vault/audit.log | grep -o '"type": *"[a-z]*"'
```

On a systemd host use the provided logrotate file
([`config/logrotate-vault-audit.conf`](config/logrotate-vault-audit.conf)): it rotates daily
or at 500 MB, keeps 30 compressed copies and runs `systemctl reload vault` from `postrotate`.
It deliberately avoids `copytruncate`, because Vault would keep writing to the truncated old
file through its open handle.

Compressed archives remain sensitive: ship them to the protected log store, then remove local
copies per retention.

## 2. Replace a device or change its options

Vault cannot update a device in place. Enable the replacement under a new path first, confirm
it records traffic, then disable the old device; this keeps at least one healthy destination at
every moment.

```bash
# 2a. Add the replacement destination (example: a socket collector on another host).
vault audit enable -path=socket socket \
  address="<COLLECTOR_HOST>:9100" socket_type="tcp" write_timeout="2s" \
  hmac_accessor=false elide_list_responses=true

# 2b. Confirm both devices see new requests before removing the old one.
vault audit list -detailed
vault kv get secret/audit-demo/one > /dev/null

# 2c. Retire the old device. Existing log files stay on disk untouched.
vault audit disable file-archive/
vault audit list -detailed
```

Changing the options of the same path means disable and re-enable. **Re-enabling creates a new
hash key**: hashes written before the change cannot be reproduced with `sys/audit-hash` after
it, and hashes from two devices never match each other. Record the change time in your change
log so investigators know which hash generation applies to which log segment.

If you must replace the last remaining device: disable and re-enable it in quick succession
while aware that a request arriving between the two calls finds no audit device and fails
closed; a second device avoids that window entirely.

## 3. Rotate the audit-admin token and policy

```bash
# End of the change window: the operator token revokes itself.
vault token revoke -self
unset VAULT_TOKEN

# Policy housekeeping with an admin token.
export VAULT_TOKEN="<ADMIN_TOKEN>"
vault policy write audit-admin policies/audit-admin.hcl    # re-apply after edits
vault policy delete audit-admin                            # only if no longer needed
vault policy list
```

Delete `/tmp/audit-admin-token` and any other local copies of the token.

## 4. Revoke tokens and leases found in audit review

Audit entries carry the token accessor in clear when the device was enabled with
`hmac_accessor=false`. Accessors are identifiers, not secrets, and cannot be used to
authenticate; they let you find and revoke the token that performed an action.

```bash
# Example: accessors that touched a path during an incident window.
jq -r 'select(.request.path != null and (.request.path | startswith("secret/audit-demo")))
       | .auth.accessor' /var/log/vault/audit.log | sort -u

# Resolve and revoke with an operator token (listing accessors needs sudo on
# auth/token/accessors; revoking by accessor needs update on auth/token/revoke-accessor).
vault token lookup -accessor "<ACCESSOR>"
vault token revoke -accessor "<ACCESSOR>"
vault token revoke "<TOKEN_VALUE>"

# Dynamic credentials issued through the suspicious requests:
vault lease lookup "<LEASE_ID>"
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix database/creds/<ROLE_NAME>
```

For a leaked root token use the recovery flow in [`../rekey/rotate-revoke.md`](../rekey/rotate-revoke.md):
generate a new root token from a key quorum, revoke the leaked one, then revoke every token and
lease it created.

## 5. Respond to audit failures or tampering

- **Alerting:** watch the telemetry counters `vault.audit.log_request_failure` and
  `vault.audit.log_response_failure`, and the per-device `vault.audit.<device>.log_request`
  and `vault.audit.<device>.log_response` series (see [`../telemetry/README.md`](../telemetry/README.md)).
  A rising failure counter means Vault cannot write to a destination; if it reaches every
  device, requests fail.
- **All devices failing:** requests are refused until a destination is writable again. Free
  disk space, fix directory permissions or the collector, then confirm recovery with
  `vault audit list -detailed` and a test request.
- **Suspected tampering:** before touching anything, copy the files to the evidence store
  (`sudo cp --preserve=all` or your forensic process), then compare configured devices and
  destinations with the expected baseline (`vault audit list -detailed`), inspect node access
  and logrotate history, and review gaps in sequence. Device changes are themselves API calls
  and are recorded by the devices that remain enabled.
- **Recovery:** disable a compromised destination with `vault audit disable <path>/`, enable a
  clean replacement under a new path, and rebuild the retired destination before re-enabling
  it. Never enable `log_raw=true` as an emergency workaround; it writes values in clear.

## 6. Full teardown (decommissioned cluster or lab)

```bash
# Only when no further requests will be served by this cluster.
vault audit disable socket/            # if enabled
vault audit disable syslog/
vault audit disable file-archive/
vault audit disable file/
vault audit list -detailed             # empty
```

After the last device is disabled, requests are no longer recorded; only do this on a cluster
about to be decommissioned or on a throwaway lab. Keep existing log files for their retention
period, then destroy them through your secure deletion process. For the dev-server lab:

```bash
unset VAULT_ADDR VAULT_TOKEN
rm -rf /tmp/vault-audit-lab /tmp/audit-admin-token
```

## 7. Verify

```bash
vault audit list -detailed                 # devices present with expected options
vault read -format=json sys/seal-status > /dev/null
sudo tail -n 1 /var/log/vault/audit.log | head -c 200; echo   # newest entry, hashed values only
sudo ls -l /var/log/vault/                 # active file 0600, rotated archives present
bash verify.sh                             # read-only: device count, metadata, capability probes
```
