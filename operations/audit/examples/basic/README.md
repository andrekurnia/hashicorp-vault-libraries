# audit devices — basic walkthrough

This walkthrough uses `vault server -dev`, an **in-memory, local development only** server that
starts unsealed with a printed root token. Nothing survives a restart, so it is safe to
experiment with enabling, disabling and rotating audit devices. Lab files live under
`/tmp/vault-audit-lab`. Never use real secrets or tokens here.

The lab enables two **file** devices so no syslog daemon or collector is required; production
uses at least two devices of different types. The production commands are in
[`../../config/enable-audit.sh`](../../config/enable-audit.sh),
[`../../config/audit-device.json`](../../config/audit-device.json) and the logrotate snippet
[`../../config/logrotate-vault-audit.conf`](../../config/logrotate-vault-audit.conf).

Run steps 1 and 2 in two terminals from this folder (`operations/audit/examples/basic`).

## 1. Start the lab server (terminal 1)

```bash
vault server -dev
```

Copy the printed `Root Token` as `<DEV_ROOT_TOKEN>` and leave the server running.

## 2. Create the audit-admin policy and token (terminal 2)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
vault status                                   # Sealed: false

vault policy write audit-admin ../../policies/audit-admin.hcl
umask 077
vault token create -policy=audit-admin -ttl=30m -max-ttl=2h \
  -display-name=audit-ops -field=token > /tmp/audit-admin-token

# Switch to the short-lived audit-admin token for audit operations; test traffic in
# steps 4, 6 and 7 explicitly uses the root token because audit-admin cannot write data.
unset VAULT_TOKEN
export VAULT_TOKEN="$(cat /tmp/audit-admin-token)"
```

## 3. Confirm nothing is logged yet, then enable two devices

```bash
vault audit list -detailed                     # no devices yet: Vault records nothing

mkdir -m 0700 -p /tmp/vault-audit-lab

# Primary file device: JSON lines, mode 0600, unhashed accessors for token tracing,
# list responses elided so large listings are not written out.
vault audit enable -path=file file \
  file_path=/tmp/vault-audit-lab/audit-primary.log \
  mode="0600" hmac_accessor=false elide_list_responses=true

# Second device. In production this would be syslog or socket to a remote collector
# (see ../../config/enable-audit.sh); the lab uses a second file to avoid extra daemons.
vault audit enable -path=file-archive file \
  file_path=/tmp/vault-audit-lab/audit-secondary.log \
  mode="0600" hmac_accessor=false elide_list_responses=true

vault audit list -detailed
```

Both commands print `Success! Enabled the file audit device at: file/` and `file-archive/`.
From this moment Vault writes an entry for every audited request to **both** files; if it
cannot write to any enabled device it refuses the request (fail-closed).

## 4. Generate audited requests and inspect the log

The audit-admin token cannot mount or write secrets, so the test traffic uses the root token
and the walkthrough then switches back to the short-lived audit-admin token.

```bash
unset VAULT_TOKEN
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"

# A dedicated KV v2 mount with explicit lease TTLs, only to generate auditable requests.
# (The dev server already has KV v2 at secret/; do not enable a second mount there.)
vault secrets enable -path=kv-audit -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv
vault kv put kv-audit/audit-demo/one note="changeme"
vault kv put kv-audit/audit-demo/two note="changeme"
vault kv get kv-audit/audit-demo/one > /dev/null
vault kv list kv-audit/audit-demo/

unset VAULT_TOKEN
export VAULT_TOKEN="$(cat /tmp/audit-admin-token)"
```

Look at what was recorded (without dumping the whole file):

```bash
# The paths requested are in the clear.
grep -o '"path": *"[^"]*audit-demo[^"]*"' /tmp/vault-audit-lab/audit-primary.log | sort -u

# String values are HMAC-SHA256 hashes, never the literal secret text.
grep -c 'changeme' /tmp/vault-audit-lab/audit-primary.log          # 0
grep -o '"note": *"[^"]*"' /tmp/vault-audit-lab/audit-primary.log | head -n 2
# -> "note": "hmac-sha256:..."
```

Both `audit-primary.log` and `audit-secondary.log` receive the same requests. Accessors (the
token identifier) are logged in clear because `hmac_accessor=false`, so an entry can be traced
back to a token with `vault token lookup -accessor "<ACCESSOR>"`.

## 5. Match a known value with sys/audit-hash

Each audit device has its own hash key, so the same input hashes differently on each device:

```bash
vault write sys/audit-hash/file input="changeme"
vault write sys/audit-hash/file-archive input="changeme"
```

The `hash` printed for `file` is the `hmac-sha256:...` value you saw in `audit-primary.log`;
the one for `file-archive` matches `audit-secondary.log`. Neither command writes to the log.

## 6. Rotate the file by renaming it and sending SIGHUP

Vault keeps the log file open. Rename it, signal Vault, and Vault creates a new file at the
configured `file_path` with the configured mode:

```bash
mv /tmp/vault-audit-lab/audit-primary.log /tmp/vault-audit-lab/audit-primary.log.1
kill -HUP "$(pgrep -f 'vault server -dev' | head -n 1)"

# Produce one more request (as root: the audit-admin token cannot read KV data), then confirm
# the fresh file exists with mode 0600.
VAULT_TOKEN="<DEV_ROOT_TOKEN>" vault kv get kv-audit/audit-demo/two > /dev/null
ls -l /tmp/vault-audit-lab/
```

The renamed `audit-primary.log.1` holds everything up to the signal; the recreated
`audit-primary.log` holds the requests after it. On a systemd host the equivalent is
`sudo systemctl reload vault` (the unit in [`../../../raft-ha/config/vault.service`](../../../raft-ha/config/vault.service)
defines `ExecReload=/bin/kill --signal HUP $MAINPID`), driven by logrotate
([`../../config/logrotate-vault-audit.conf`](../../config/logrotate-vault-audit.conf)).

## 7. Disable one device and re-enable it (new hash key)

```bash
vault audit disable file-archive/                 # single destination failure, file/ keeps logging
VAULT_TOKEN="<DEV_ROOT_TOKEN>" vault kv get kv-audit/audit-demo/one > /dev/null  # still succeeds: file/ is healthy

# Re-enabling creates a NEW hash key for file-archive: old hashes in audit-secondary.log
# can no longer be matched with sys/audit-hash/file-archive.
vault audit enable -path=file-archive file \
  file_path=/tmp/vault-audit-lab/audit-secondary.log \
  mode="0600" hmac_accessor=false elide_list_responses=true

vault write sys/audit-hash/file-archive input="changeme"
```

Existing log files are never deleted or rewritten by disable or enable.

## 8. Verify and check capabilities

```bash
bash ../../verify.sh
```

Expected highlights:

- `[OK] 2 audit devices enabled`, with selected metadata only (types, descriptions, options).
- Capability probes: `sys/audit -> read, sudo`; `sys/audit/file -> create, delete, read, sudo, update`;
  `sys/audit-hash/file -> update`; `sys/audit-hash/syslog -> update`.

Leaving `file-archive/` disabled makes the script report `[WARN] only 1 audit device enabled` —
re-enable it or enable a syslog/socket device before finishing.

## 9. Rotate, revoke and tear down

```bash
# End of the change window: the operator token revokes itself.
vault token revoke -self
unset VAULT_TOKEN

# Policy cleanup needs an admin token (<DEV_ROOT_TOKEN> for this lab).
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
vault policy delete audit-admin
vault token revoke -self

# Terminal 1: press Ctrl+C to stop the in-memory, local development only server.
unset VAULT_ADDR VAULT_TOKEN
rm -rf /tmp/vault-audit-lab /tmp/audit-admin-token
```

The dev server keeps its audit configuration in memory only, so stopping it ends the lab.
For log shipping, retention, device replacement, token revocation from audit findings and
emergency procedures see [`../../rotate-revoke.md`](../../rotate-revoke.md).

## What just happened

- Two audit devices were enabled on root-protected endpoints using a short-lived token whose
  policy carries `sudo` only on `sys/audit` and `sys/audit/*`.
- Every audited request went to **both** devices. Request paths and metadata were recorded in
  the clear; string values were replaced by HMAC-SHA256 hashes with a **per-device** key, shown
  by matching `sys/audit-hash/<device>` output against the log.
- Renaming the file and sending `SIGHUP` made Vault reopen `file_path` and create a fresh
  0600 file; with `logrotate` the same signal is sent by `systemctl reload vault`.
- Disabling one device did not stop requests because the other device kept logging. Re-enabling
  it created a new hash key, so hashes are only comparable within one device generation.
- `elide_list_responses=true` keeps large list responses out of the log, and
  `hmac_accessor=false` keeps token accessors visible for tracing tokens back from the log.
