# Audit devices — record every Vault request and response to file, syslog or socket destinations

Edition: Vault OSS (no Enterprise features required)

Minimum Vault version: 1.15 (device types, options and endpoints shown exist in 1.15+)

## What it is

Audit devices are Vault's request log. Once at least one device is enabled, Vault writes a JSON
entry for every request it handles — who authenticated (token accessor, policies), which path
and operation were requested, the request data, and the response or error. Three device types
exist in Vault OSS:

| Device | Writes to | Key options |
| --- | --- | --- |
| `file` | A local file as newline-delimited JSON | `file_path`, `mode`, `log_raw`, `hmac_accessor`, `elide_list_responses`, `prefix`, `format` |
| `syslog` | The local syslog daemon | `tag`, `facility`, `log_raw`, `hmac_accessor`, `elide_list_responses` |
| `socket` | A TCP or UDP collector | `address`, `socket_type` (`tcp`/`udp`), `write_timeout`, `log_raw`, `hmac_accessor`, `elide_list_responses` |

String values in requests and responses are replaced by HMAC-SHA256 hashes (for example
`"hmac-sha256:..."`), computed with a per-device hash key. Paths, operations and non-string
values (numbers, booleans) are logged as-is. Vault is **fail-closed**: if it cannot write a
request to at least one enabled audit device, it refuses the request.

## When to use it / When NOT to use it

Use it when:

- You need a record of every access to secrets and every administrative change — the normal
  baseline for production clusters, compliance and incident forensics.
- You want to know which token accessed which path and when, and map that to a person or
  workload through token accessors.
- You need a tamper-evident trail shipped to a protected log store (use at least two devices of
  different types, one of them remote).

Do **not** use it when:

- You need metrics, dashboards or alert thresholds — that is telemetry
  ([`../telemetry/README.md`](../telemetry/README.md)). Audit logs are event records, not
  time series.
- You want to read secret values back out of the log. Values are hashed by design; enabling
  `log_raw=true` to recover them turns your audit log into a secret store and defeats the
  purpose.
- You need backups or point-in-time recovery — audit logs are not a substitute for snapshots
  ([`../snapshot-restore/README.md`](../snapshot-restore/README.md)).
- You are debugging an application error and want stack traces; use Vault's server log and
  `vault monitor`.
- You expect unauthenticated lifecycle calls to appear: seal status, health, init, unseal,
  rekey share submission, Raft join/bootstrap and similar endpoints are exempt (see below).

## How it works

- **Pipeline.** For each request Vault builds a request entry before the handler runs and a
  response entry after it finishes, then writes both to every enabled device. The device
  configuration and each device's hash key live in Vault's storage, so the set of devices is
  cluster-wide and identical on every node; a file device writes to the local path on whichever
  node served the request, so every node needs its own writable log directory.
- **Hashing.** Vault replaces string values with an HMAC-SHA256 digest keyed by a random salt
  generated when the device is enabled. `vault write sys/audit-hash/<device> input="<STRING>"`
  returns the hash the named device would record for that string, letting you test whether a
  known secret or path value appears in that device's log without reversing anything. Each
  device has its own key, so the same input hashes differently across devices, and disabling
  and re-enabling a device generates a new key.
- **Fail-closed.** Vault attempts to write to **all** enabled devices. If at least one write
  succeeds, the request proceeds; failures on the others are logged and counted. If no device
  can be written to, the request is refused — with every device broken, Vault stops serving
  requests. Telemetry exposes `vault.audit.log_request_failure`,
  `vault.audit.log_response_failure`, `vault.audit.<device>.log_request` and
  `vault.audit.<device>.log_response`.
- **Common options.** `elide_list_responses=true` omits the keys returned by list operations
  (only a count is recorded), which keeps large listings out of the log; `hmac_accessor=false`
  logs token accessor IDs in clear so an entry can be tied to a token with
  `vault token lookup -accessor` and revoked with `vault token revoke -accessor`; `log_raw=true`
  disables hashing for that device and should not be used on production devices;
  `format=json` is the default.
- **Rotation.** Only the `file` device is rotated by Vault: rename the active file, send
  `SIGHUP` to the Vault process (`sudo systemctl reload vault` with the unit from
  [`../raft-ha/config/vault.service`](../raft-ha/config/vault.service)), and Vault closes the
  old handle and opens a fresh file at `file_path` with the configured `mode`. `syslog` and
  `socket` devices are rotated by the daemon or collector that receives them. `mode` must not
  contain executable bits; `mode="0000"` leaves an existing file's permissions unchanged.
- **Exempt endpoints.** Vault does not audit unauthenticated lifecycle endpoints:
  `sys/init`, `sys/seal-status`, `sys/seal`, `sys/unseal`, `sys/step-down`, `sys/leader`,
  `sys/health`, `sys/rekey/init`, `sys/rekey/update`, `sys/rekey/verify`, the matching
  `/sys/rekey-recovery-key/init|update|verify` paths, `sys/storage/raft/bootstrap`,
  `sys/storage/raft/join` and `sys/internal/ui/feature-flags`; `sys/metrics`, `sys/pprof/*` and
  `sys/in-flight-req` are also skipped when called without a token. This is why key-share
  submissions never land in audit logs.
- **Access control.** `vault audit list` reads `sys/audit`. Enabling, reading a specific device,
  changing and disabling devices act on `sys/audit/<path>`; both endpoints are root-protected,
  so a policy needs `sudo` in addition to the capability. `sys/audit-hash/<device>` needs
  `update` without `sudo`. See [`policies/audit-admin.hcl`](policies/audit-admin.hcl).
- **Per-mount tuning.** A mount can list field names that should not be hashed through the
  `audit_non_hmac_request_keys` and `audit_non_hmac_response_keys` tuning parameters, for
  example a non-secret request identifier you need to search for in the log.

## Prerequisites

- Vault 1.15 or later running, and an admin or root token to create the policy and token.
- On every node that serves requests: a local directory for file devices
  (`sudo install -d -o vault -g vault -m 0700 /var/log/vault`) with enough space for the
  expected request volume between rotations.
- A decision on the device set: one local `file` device (0600) plus at least one device of a
  different type — `syslog` to the host daemon, or `socket` to a collector on another host.
  A second device keeps logging alive when the first destination fails and gives you a copy to
  ship off-host.
- For `syslog`: a running syslog/journald daemon and a facility your daemon accepts (for
  example `AUTH`). For `socket`: a reachable collector address and port, and a `write_timeout`
  the collector can meet.
- A log transport and protected store (append-only or WORM storage, or a SIEM that ships and
  retains entries) plus alerting on the audit failure telemetry and on log gaps.
- `logrotate` (or an equivalent) and the snippet in
  [`config/logrotate-vault-audit.conf`](config/logrotate-vault-audit.conf).
- Awareness that enabling the first device is a fail-closed dependency: if that destination
  becomes unwritable, requests start failing.

## Step-by-step walkthrough

### 1. Prepare the nodes and check current state

```bash
export VAULT_ADDR="https://<ACTIVE_NODE_HOSTNAME>:8200"
export VAULT_TOKEN="<ROOT_OR_ADMIN_TOKEN>"

vault status                              # Initialized true, Sealed false
vault audit list -detailed                # record what exists today (often nothing)

# On every node that serves requests:
sudo install -d -o vault -g vault -m 0700 /var/log/vault
```

### 2. Create the audit-admin policy and a short-lived token

```bash
vault policy write audit-admin policies/audit-admin.hcl

umask 077
vault token create -policy=audit-admin -ttl=30m -max-ttl=2h \
  -display-name=audit-ops -field=token > /tmp/audit-admin-token

unset VAULT_TOKEN
export VAULT_TOKEN="$(cat /tmp/audit-admin-token)"
```

### 3. Enable the primary file device

```bash
vault audit enable -path=file file \
  file_path="/var/log/vault/audit.log" \
  mode="0600" \
  hmac_accessor=false \
  elide_list_responses=true
```

Expected: `Success! Enabled the file audit device at: file/`. The same payload is available as
[`config/audit-device.json`](config/audit-device.json) for API clients. Immediately after this
command Vault is logging every audited request to this node's file.

### 4. Enable a second device of a different type

Choose one (or both) depending on your environment:

```bash
# Option A — syslog to the local daemon. tag prefixes each message.
vault audit enable -path=syslog syslog \
  tag="vault" facility="AUTH" \
  hmac_accessor=false elide_list_responses=true

# Option B — socket to a collector on another host.
vault audit enable -path=socket socket \
  address="<COLLECTOR_HOST>:9100" socket_type="tcp" write_timeout="2s" \
  hmac_accessor=false elide_list_responses=true
```

The script [`config/enable-audit.sh`](config/enable-audit.sh) runs the file + syslog baseline
(and the socket device when `SOCKET_ADDRESS` is set) against an active node. Enabling is
one-shot: a second run against the same paths fails with "path already in use"; disable a
device to change its options.

### 5. Review the enabled devices

```bash
vault audit list -detailed
```

Check that each device shows the expected type, destination and options: `file_path`,
`mode 0600`, `hmac_accessor false`, `elide_list_responses true`; for syslog the `tag` and
`facility`; for socket `address`, `socket_type` and `write_timeout`. Confirm `log_raw` is not
set to `true`.

### 6. Exercise the devices and inspect the log

The audit-admin token cannot write data, so switch to an admin/root token for the test traffic,
then switch back for the hash checks.

```bash
unset VAULT_TOKEN
export VAULT_TOKEN="<ROOT_TOKEN>"

# A dedicated KV v2 mount with explicit lease TTLs, used only to generate auditable requests.
vault secrets enable -path=kv-audit -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv
vault kv put kv-audit/audit-demo/one note="changeme"
vault kv get kv-audit/audit-demo/one > /dev/null
vault kv list kv-audit/audit-demo/

unset VAULT_TOKEN
export VAULT_TOKEN="$(cat /tmp/audit-admin-token)"

# Paths and operations are recorded in clear.
sudo grep -o '"path": *"[^"]*audit-demo[^"]*"' /var/log/vault/audit.log | sort -u

# String values are hashed: the literal value is absent.
sudo grep -c 'changeme' /var/log/vault/audit.log          # 0
sudo grep -o '"note": *"[^"]*"' /var/log/vault/audit.log | head -n 2
```

Each entry is one JSON object with `time`, `type` (`request` or `response`), `auth`,
`request`, `response` and `error`. Confirm the same requests also reached the syslog/socket
destination through your daemon or collector.

### 7. Match a known value with sys/audit-hash

```bash
vault write sys/audit-hash/file input="changeme"
vault write sys/audit-hash/syslog input="changeme"        # if enabled: per-device key, different hash
```

Compare the first hash with the `hmac-sha256:...` value from `/var/log/vault/audit.log`. The
hash command is read-only with respect to the log and needs `update` on `sys/audit-hash/<device>`.

### 8. Set up file rotation

Manual drill on one node (the file device reopens `file_path` on SIGHUP):

```bash
sudo mv /var/log/vault/audit.log /var/log/vault/audit.log.$(date -u +%Y%m%dT%H%M%SZ)
sudo systemctl reload vault                  # ExecReload = kill -HUP $MAINPID
vault read -format=json sys/seal-status > /dev/null
sudo ls -l /var/log/vault/audit.log          # recreated, mode 0600, owner vault
```

Install [`config/logrotate-vault-audit.conf`](config/logrotate-vault-audit.conf) as
`/etc/logrotate.d/vault-audit` on every node, test it with
`sudo logrotate --debug /etc/logrotate.d/vault-audit`, and ship rotated files off-host before
local retention expires. Do not use `copytruncate`.

### 9. Verify, then close the window

```bash
bash verify.sh                             # device count, metadata, capability probes
vault token revoke -self
unset VAULT_TOKEN
rm -f /tmp/audit-admin-token
```

Keep the policy for future audit changes, or delete it with an admin token
(`vault policy delete audit-admin`).

## Verification

| Check | Command | Expected |
| --- | --- | --- |
| Devices enabled | `vault audit list -detailed` | `file/` plus at least one of `syslog/`, `socket/`; `log_raw` absent or false |
| Device count | `bash verify.sh` | `[OK] 2 audit devices enabled` (a single device reports `[WARN]`) |
| Requests recorded | `vault kv put ...` then read the file | New `request` and `response` JSON entries appear |
| Values hashed | `sudo grep -c '<TEST_VALUE>' /var/log/vault/audit.log` | `0`; the field shows `hmac-sha256:...` |
| Hash reproducible | `vault write sys/audit-hash/file input="<TEST_VALUE>"` | Matches the hash in that device's log |
| Accessors traceable | `vault token lookup -accessor "<ACCESSOR>"` | Resolves to the token's display name and policies |
| File rotated cleanly | rename + `systemctl reload vault`, then `sudo ls -l /var/log/vault/` | New active file mode `0600`; rotated file holds earlier entries |
| Failure signal wired | Telemetry scrape | `vault.audit.<device>.log_request`/`log_response` increasing; failure counters at zero |
| Token boundaries | `bash verify.sh` capability probes | `sys/audit -> read, sudo`; `sys/audit/file -> create, delete, read, sudo, update`; `sys/audit-hash/file -> update` |

## Rotation and revocation

- **Log files.** Rotate daily or at a size threshold (snippet uses 500 MB / 30 archives) with
  rename + SIGHUP, then ship off-host. Only `file` devices rotate through Vault; syslog and
  socket destinations rotate at the daemon or collector.
- **Devices.** Enable a replacement under a new path before disabling the old one; never leave
  the cluster with zero devices while planning to add one later — every request in that gap is
  unrecorded, and a request arriving when the only device is unreadable fails closed. Changing
  options of an existing path means disable + enable, which creates a new hash key; record the
  change time so hash generations can be told apart.
- **Tokens.** The audit-admin token lives for one change window and revokes itself; the
  audit-admin policy is re-applied when edited and deleted when no longer needed.
- **Revocation from findings.** Use accessors from audit entries to revoke the offending tokens
  (`vault token revoke -accessor`) and their dynamic leases (`vault lease revoke`), then follow
  the root-token procedure in [`../rekey/rotate-revoke.md`](../rekey/rotate-revoke.md) if a
  root token is involved.
- Full procedures, failure response and teardown: [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Requests fail with audit errors | Vault cannot write to **any** enabled device (fail-closed) | Fix the destination: directory permissions, disk space, collector reachability; confirm with `vault audit list -detailed` and a test request |
| File device errors after enabling | `/var/log/vault` missing, not owned by the Vault user, or no space | `sudo install -d -o vault -g vault -m 0700 /var/log/vault`; check `df`; mode must not include executable bits (`0600`); `mode="0000"` leaves existing permissions as they are |
| `permission denied` enabling, disabling or listing a device | Token lacks the audit-admin grants; `sys/audit*` is root-protected | Use a token with `read`+`sudo` on `sys/audit` and `create/read/update/delete`+`sudo` on `sys/audit/*` |
| `vault write sys/audit-hash/file` denied | Token lacks `update` on `sys/audit-hash/*` | Grant `update` on `sys/audit-hash/*` (no `sudo` needed) |
| Hash from `sys/audit-hash/file` does not match an entry in another device's log | Each device has its own hash key | Use `sys/audit-hash/<device>` for the device whose log you are checking |
| Hash does not match entries written earlier | Device was disabled and re-enabled (new hash key), or the log is from another cluster | Compare only within one device generation; note re-enable times in the change log |
| After rotation entries still go to the old file, or no new file appears | Vault was not signalled, wrong pid, or `copytruncate` was used | Rename, then `sudo systemctl reload vault` or `kill -HUP <VAULT_PID>`; avoid `copytruncate`; confirm `file_path` in `vault audit list -detailed` |
| syslog device shows enabled but nothing arrives | Local daemon not running, facility filtered, or container has no syslog socket | Check daemon config for the chosen facility; use the `socket` device to a collector instead |
| Socket device errors or times out | Collector down, wrong host/port, firewall, or slow collector vs `write_timeout` | Start/repair the collector; raise `write_timeout` only after fixing latency; a healthy second device keeps requests flowing |
| `vault audit list` is healthy but health checks are missing from the log | Exempt endpoints (health, seal-status, init, unseal, rekey share submission, etc.) are not audited | Expected; audit a normal API call such as `vault kv list` to see entries |
| Log volume grows very fast | Large list responses or noisy polling and token renewals | Set `elide_list_responses=true`; review lease-renewal frequency; apply rotation/retention |
| Unknown option or failed enable after a previous attempt | Path already in use, or option name wrong | `vault audit list -detailed`; disable the path before re-enabling with corrected options |
| After a snapshot restore the devices are unexpected | Audit device configuration and hash keys are part of Vault's stored state and come back with the snapshot | Re-apply the intended configuration from [`config/enable-audit.sh`](config/enable-audit.sh); ship logs continuously so restored clusters cannot rewrite history |

## Security notes

- **Audit logs are sensitive even hashed.** They reveal paths, operations, metadata, IPs and
  policies. Store file logs in a directory owned by the Vault user with mode `0700` and files
  at `0600`, ship them off-host, and restrict access to the log store. Never enable
  `log_raw=true` on a production device: it writes request and response values, including
  secrets, in clear.
- **Hashes are not encryption.** A low-entropy value can be guessed and confirmed with
  `sys/audit-hash/<device>`. Use `audit_non_hmac_request_keys`/`audit_non_hmac_response_keys`
  only for identifiers that are safe to store in clear, and keep the identities of
  high-value secrets out of log-adjacent systems.
- **`hmac_accessor=false` is intentional.** Accessors are non-secret identifiers that let you
  trace an entry to a token and revoke it; without them incident response cannot connect audit
  entries to credentials.
- **Two destinations, one remote.** One local file plus one syslog or socket destination (at
  least one off-host) protects against a single destination failing and gives you an offsite
  copy. Remember that a request only fails when **no** device can be written; a wedged local
  disk with a healthy remote collector keeps Vault serving and gaps your local file.
- **Least privilege.** [`policies/audit-admin.hcl`](policies/audit-admin.hcl) grants only
  `sys/audit`, `sys/audit/*` and `sys/audit-hash/*`. `sudo` appears only on the two
  root-protected blocks (`sys/audit` and `sys/audit/*`), as Vault requires. Hand this token to
  an operator for one change window (`30m`, max `2h`); applications and monitoring never need
  it.
- **Integrity.** Prefer append-only or WORM storage and off-host shipping with timestamps;
  alert on gaps, on `vault.audit.log_request_failure` / `vault.audit.log_response_failure`, and
  on unexpected changes to the device list. Review device changes and rotations in the audit
  log itself.
- **Snapshot interplay.** Audit device configuration lives in Vault's stored state, so a
  snapshot restore brings back the devices and hash keys that existed when the snapshot was
  taken. Continuous shipping is what makes the trail survive a restore.
- **What is not logged.** Unauthenticated lifecycle endpoints (health, seal status, init,
  unseal, rekey share submission, Raft join/bootstrap) are exempt by design. Record ceremonies
  in your change system.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Policy: [`policies/audit-admin.hcl`](policies/audit-admin.hcl)
- Config: [`config/enable-audit.sh`](config/enable-audit.sh),
  [`config/audit-device.json`](config/audit-device.json),
  [`config/logrotate-vault-audit.conf`](config/logrotate-vault-audit.conf)
- Verification: [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling operations topics: [telemetry](../telemetry/README.md) · [Raft HA](../raft-ha/README.md) ·
  [auto-unseal](../auto-unseal/README.md) · [rekey and root tokens](../rekey/README.md) ·
  [snapshot and restore](../snapshot-restore/README.md) · [hardening](../hardening/README.md) ·
  [incident runbooks](../runbooks/README.md)
- Background: [`vault-core`](../../vault-core/README.md)
- Use cases: [C1.11 audit devices: file and a second device](../../use-cases/common/C1.11-audit-devices-file-and-second.md) ·
  [H1.4 tamper-evident audit pipeline](../../use-cases/heavy/H1.4-tamper-evident-audit-pipeline.md) ·
  [C1.13 rotate the root token](../../use-cases/common/C1.13-rotate-root-token.md)
