# hardening — a baseline hardening checklist for OSS Vault, with commands

## What it is

A practical, verifiable hardening baseline for a self-managed **Vault OSS 1.15+** deployment:
transport, memory locking, host and file permissions, audit devices, token and policy hygiene,
lease TTL bounds, request limits, plugin directory lockdown, telemetry scoping, backups and the
systemd unit. Every control in the table below has a check you can run, and most are exercised by
the read-only scripts in this folder:

- [`config/vault-hardened.hcl`](config/vault-hardened.hcl) — annotated server configuration
  (TLS listener, Raft storage, request bounds, telemetry, `disable_mlock = false`);
- [`config/vault.service`](config/vault.service) — hardened systemd unit;
- [`config/check-posture.sh`](config/check-posture.sh) — read-only posture checklist that talks to
  the Vault API and prints `[OK]` / `[FAIL]`;
- [`policies/hardening-auditor.hcl`](policies/hardening-auditor.hcl) — read-only policy for the
  posture auditor;
- [`verify.sh`](verify.sh) — read-only repository verification for this topic.

This folder does not cover auto-unseal design (see
[`../auto-unseal/README.md`](../auto-unseal/README.md)), audit device design beyond "two or more"
(see [`../audit/README.md`](../audit/README.md)), or operational monitoring (see
[`../telemetry/README.md`](../telemetry/README.md)).

## When to use it / When NOT to use it

Use it when:

- you are preparing a new Vault OSS deployment for production and want a checklist with commands,
  not slogans;
- you are reviewing an existing deployment against a baseline (run `config/check-posture.sh` with
  a `hardening-auditor` token and attach the output as evidence);
- you are writing policy-as-code checks and want to see which controls are API-visible and which
  are host-side only.

Do **not** use it as:

- a replacement for your own threat model or compliance framework — it is a baseline, not a
  certification;
- a set of copy-paste values for production: every hostname, path and certificate value in the
  files is a placeholder (`<NODE_HOSTNAME>`, `<NODE_ID>`, ...);
- a procedure for live clusters — apply it in a change window with a snapshot first, and treat
  the dev-server walkthrough as local-only.

## How it works

The checklist splits into **API-visible controls** (scriptable against a running server) and
**host-side controls** (must be checked on the node or in configuration management). The posture
script probes the API-visible set; the table marks which is which.

| Control | What good looks like | How to check | Expected |
| --- | --- | --- | --- |
| Transport encryption | Every non-loopback listener has `tls_cert_file` / `tls_key_file`, `tls_min_version = "tls12"` or `"tls13"`, `tls_max_version = "tls13"` | `config/vault-hardened.hcl` review; `check-posture.sh` section 1 | `VAULT_ADDR` starts with `https://`; plain http only on a documented local dev server |
| Memory locking | `disable_mlock = false`; unit grants only `CAP_IPC_LOCK` with `LimitMEMLOCK=infinity`; swap disabled | Host: `swapon --show` (no output), `systemctl cat vault`; config review | Swap empty; `disable_mlock = false` present; `NoNewPrivileges=true` |
| Process confinement | systemd unit with `ProtectSystem=strict`, `ReadWritePaths=/vault/data`, `ProtectHome=true`, `PrivateTmp=true`, `PrivateDevices=true`, `User=vault` | `systemd-analyze security vault.service`; unit review | Low exposure score; unit matches [`config/vault.service`](config/vault.service) |
| File permissions | Data dir owned by `vault` with mode `0700` (or `0750`), config `0640 root:vault`, plugin dir `0750 root:vault` | Host: `stat -c '%U:%G %a' /vault/data /etc/vault/vault.hcl /opt/vault/plugins` | `vault:vault 700`, `root:vault 640`, `root:vault 750` |
| Audit devices | Two or more enabled devices of different types (for example `file/` plus `syslog/`) | `vault audit list`; `check-posture.sh` section 3 | At least two devices listed, none failed to enable |
| Root token usage | Root token stored offline for break-glass only; daily work uses scoped short-TTL tokens | `check-posture.sh` section 7 (`vault token lookup`); `vault token lookup -accessor "<ACCESSOR>"` | Current token does not carry the `root` policy; TTL is finite and short |
| Human authentication | No static password auth for humans (`userpass/` disabled); OIDC, or short-lived tokens issued per task | `vault auth list`; `check-posture.sh` section 4 | `userpass/` absent; expected auth methods only |
| Least-privilege policies | No `"*"` capabilities; `sudo` only on root-protected endpoints with a comment explaining why; wildcards only as single trailing `/*` | `vault policy list` + `vault policy read <name>`; `check-posture.sh` section 6 | No policy grants `"*"`; every `sudo` block is justified |
| Lease TTL bounds | Every mount sets explicit `default_lease_ttl` and `max_lease_ttl`; no mount left at `system` defaults | `vault secrets list -detailed` (Default TTL and Max TTL columns) | Numeric TTLs on every mount; tune with `vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h <mount>/` |
| Request bounds | Listener sets `max_request_size = 33554432` (32 MiB default) and HTTP timeouts; oversized requests rejected | `config/vault-hardened.hcl` review | Values present; no unbounded timeout |
| Raw storage endpoint | `raw_storage_endpoint` left unset (default `false`) | Config review: `grep -n raw_storage_endpoint /etc/vault/vault.hcl` | No match |
| Integrated storage ports | `cluster_address` set, served over TLS by the same listener; single-node dev clusters are not production | `vault operator raft list-peers`; listener `cluster_address` review | Three or more voters in production; cluster port reachable only from peers |
| Plugin directory | `plugin_directory` owned `root:vault 0750`, binaries checksum-pinned in the catalog | Host `stat`; `vault plugin list <type>`; see [`../plugins/README.md`](../plugins/README.md) | `root:vault 750`; only intended plugins registered |
| Backup and restore | Snapshots taken on a schedule, copied off-host, and a restore drill completed | `vault operator raft snapshot save <FILE>`; see [`../snapshot-restore/README.md`](../snapshot-restore/README.md) | Restore drill dated within the last quarter |
| Telemetry exposure | `unauthenticated_metrics_access = false`; scraping uses a `metrics-reader` token; metrics carry no secret material | Listener `telemetry` stanza review; [`../telemetry/README.md`](../telemetry/README.md) | Metrics reachable only with a token; no secret values in metric labels |
| UI exposure | `ui = false` unless operators use the web UI on that listener | `config/vault-hardened.hcl` review | Deliberate choice recorded |

`config/check-posture.sh` covers the API-visible rows (1, 2, 3, 4, 6, 7 above); the remaining rows
are host-side and are printed as a reminder at the end of the script.

## Prerequisites

- Vault OSS **1.15+**. The listener fields used in `config/vault-hardened.hcl` (`tls_min_version`,
  `tls_max_version`, `tls_reload_interval`, `max_request_size`, HTTP timeouts) are available in this
  release line; `tls_reload_interval` requires 1.14 or newer.
- `config/check-posture.sh` needs only the `vault` CLI and `bash`; run it with a token holding the
  `hardening-auditor` policy (or an operator token) and `VAULT_ADDR` exported.
- Host-side checks need root on the Vault node (`swapon`, `stat`, `systemd-analyze`).
- Placeholders to replace in the configuration files: `<NODE_ID>`, `<NODE_HOSTNAME>`,
  `<LEADER_HOSTNAME>`, `<VAULT_ADDR>`, `<ROOT_TOKEN>`, `<AUDITOR_TOKEN>`.

## Step-by-step walkthrough

1. **Review the baseline configuration.** Read [`config/vault-hardened.hcl`](config/vault-hardened.hcl)
   and copy it to `/etc/vault/vault.hcl` on each node, replacing every placeholder. It enables
   TLS-only listening with `tls_min_version = "tls12"`, sets `max_request_size`, keeps
   `disable_mlock = false`, disables `ui`, and declares Raft storage under `/vault/data`.

   ```bash
   sudo install -d -o vault -g vault -m 0700 /vault/data
   sudo install -d -o root -g vault -m 0750 /etc/vault /etc/vault/tls /opt/vault/plugins
   sudo install -o root -g vault -m 0640 config/vault-hardened.hcl /etc/vault/vault.hcl
   ```

2. **Prepare the host.** Create the dedicated `vault` user, disable swap (memory locking is only
   meaningful without swap), place the TLS certificate and key (`0640 root:vault`), and install the
   Vault binary.

   ```bash
   sudo swapon --show          # must print nothing
   sudo stat -c '%U:%G %a %n' /vault/data /etc/vault/vault.hcl /etc/vault/tls/vault.key /opt/vault/plugins
   ```

3. **Install the hardened systemd unit.** [`config/vault.service`](config/vault.service) runs Vault
   as `vault:vault`, confines the filesystem with `ProtectSystem=strict` and
   `ReadWritePaths=/vault/data`, and grants only `CAP_IPC_LOCK` for memory locking.

   ```bash
   sudo install -o root -g root -m 0644 config/vault.service /etc/systemd/system/vault.service
   sudo systemctl daemon-reload
   sudo systemctl enable --now vault
   systemctl status vault
   ```

   If a file audit device writes under `/var/log/vault`, add
   `ReadWritePaths=/var/log/vault` to the unit.

4. **Initialize and unseal, or configure auto-unseal.** For a Shamir-sealed cluster run
   `vault operator init -key-shares=5 -key-threshold=3` and store the unseal keys and initial root
   token offline, separately from each other. For a cloud KMS seal, follow
   [`../auto-unseal/README.md`](../auto-unseal/README.md) instead.

5. **Enable two audit devices** with the initial root token. Both types should differ so one
   failing sink does not take audit logging down:

   ```bash
   export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
   export VAULT_TOKEN="<ROOT_TOKEN>"
   vault audit enable file file_path=/var/log/vault/audit.log
   vault audit enable -path=syslog syslog
   vault audit list
   ```

6. **Write the auditor policy and issue a short-lived auditor token.**

   ```bash
   vault policy write hardening-auditor ./policies/hardening-auditor.hcl
   vault token create \
     -policy=hardening-auditor \
     -ttl=20m \
     -display-name=hardening-auditor \
     -field=token > /tmp/hardening-auditor-token
   ```

   The policy grants read-only posture endpoints plus `sudo` on the single root-protected endpoint
   it needs (`sys/audit`: listing audit devices requires `sudo` in addition to `read`). Each `sudo`
   block carries a comment saying why.

7. **Run the posture checklist.**

   ```bash
   export VAULT_TOKEN="$(cat /tmp/hardening-auditor-token)"
   bash config/check-posture.sh
   ```

   Every `[OK]` line is one control satisfied; every `[FAIL]` line names the control and what to do.
   Host-side rows are echoed as a reminder at the end — verify them on the node.

8. **Verify the repository state** with [`verify.sh`](verify.sh) (see below), then revoke the
   auditor token through [`rotate-revoke.md`](rotate-revoke.md).

The dev-server version of this walkthrough (including which `[FAIL]` lines are expected on a dev
server) is in [`examples/basic/README.md`](examples/basic/README.md).

## Verification

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
export VAULT_TOKEN="<ROOT_OR_AUDITOR_TOKEN>"
bash verify.sh
```

`verify.sh` is read-only. It reports `[OK]` / `[FAIL]` for:

- initialized and unsealed state, server version and HA mode;
- `VAULT_ADDR` transport (https vs plain http);
- the `hardening-auditor` policy being present;
- audit device listing (when the token has `read` + `sudo` on `sys/audit`), auth methods and
  secrets engines (when the token can read `sys/auth` and `sys/mounts`);
- lease TTL columns from `vault secrets list -detailed`, token metadata from `vault token lookup`,
  and capability probes for the current token.

It never prints secret values or tokens. For a stricter posture report use
`config/check-posture.sh`, which is also read-only.

## Rotation and revocation

Full commands are in [`rotate-revoke.md`](rotate-revoke.md). In summary:

- **Auditor token:** 20-minute TTL; revoke the old token by value or accessor before issuing a new
  one, and delete `/tmp/hardening-auditor-token` when done.
- **TLS certificate:** renew with your CA, install the new certificate and key atomically
  (`install` then move), then `systemctl reload vault` (SIGHUP). With `tls_reload_interval = "10m"`
  Vault also reloads certificate files periodically without a signal. Confirm the served
  certificate dates with `openssl s_client`.
- **Unseal keys and root token:** rotate with `vault operator rekey` and
  `vault operator generate-root` — see [`../rekey/README.md`](../rekey/README.md).
- **Audit devices:** reconfigure rather than disable both at once; disabling a device is a
  root-protected (`sudo`) call.
- **Policy:** `hardening-auditor` is code — edit `policies/hardening-auditor.hcl`, re-run
  `vault policy write`, and delete it only when the audit engagement ends.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `config/check-posture.sh` reports `[FAIL]` for `sys/audit` with a permission error | The auditor token lacks `sudo` on `sys/audit` — listing audit devices is root-protected | Use the policy in `policies/hardening-auditor.hcl`; confirm with `vault token capabilities sys/audit` (expect `read,sudo`) |
| `[FAIL]` for "no audit devices enabled" on a fresh server | Audit devices are not enabled by default | Enable two devices with a root/operator token: `vault audit enable file file_path=<PATH>` and a second of a different type |
| `[FAIL]` for "only 1 audit device enabled" | Single sink; a failure blocks requests once Vault cannot write audit logs | Add a second device of another type (for example `syslog`) |
| `[FAIL]` for the policies scan or an `(info: current token cannot list/read policies ...)` line | The auditor policy intentionally omits `sys/policies/acl`; run that section with an operator token or extend the policy deliberately | Run `config/check-posture.sh` with an operator token, or add `read`/`list` on `sys/policies/acl` to a separate reviewer policy |
| `vault status` shows `Sealed true` after a reboot | Shamir-sealed node needs unseal keys after every restart (by design) | Unseal with `vault operator unseal <UNSEAL_KEY>` from separate holders, or adopt auto-unseal — see `../auto-unseal/README.md` |
| Vault fails to start with a memory-lock error | `disable_mlock = false` but the unit cannot lock memory | Use `CapabilityBoundingSet=CAP_IPC_LOCK`, `AmbientCapabilities=CAP_IPC_LOCK`, `LimitMEMLOCK=infinity` as in `config/vault.service`; do not "fix" it by disabling mlock |
| Vault fails to start after installing the hardened unit with a read-only filesystem error | A path Vault writes to is outside `ReadWritePaths` (for example the file audit log) | Add the directory to `ReadWritePaths` in `/etc/systemd/system/vault.service`, then `systemctl daemon-reload && systemctl restart vault` |
| `vault audit enable file ...` fails with permission denied writing the log | With `ProtectSystem=strict` the log directory is read-only to the service | Add `ReadWritePaths=/var/log/vault` and pre-create the file owned by `vault` with mode `0600` |
| `[FAIL]` "VAULT_ADDR is plain http..." | The CLI is pointed at an http listener | For a real server, use the TLS listener address (`https://<VAULT_ADDR_HOST>:8200`) and the cluster CA; plain http is acceptable only on a local dev server |
| `systemd-analyze security vault.service` still shows a moderate score | Remaining directives (for example `MemoryDenyWriteExecute`) are optional and can break plugins or specific builds | Treat the unit in this folder as the baseline; tighten per environment and test plugins after any change |

## Security notes

- **Placeholders only.** Every hostname, path and credential reference in this folder is a
  placeholder (`<NODE_HOSTNAME>`, `<ROOT_TOKEN>`, `<UNSEAL_KEY>`, ...). Never commit real values.
- **`sudo` is a red flag you must be able to explain.** In Vault policies, `sudo` lets a token call
  root-protected endpoints (audit device management, plugin catalog writes, token accessor
  listing, step-down, and similar). The `hardening-auditor` policy grants it only on `sys/audit`,
  with a comment stating why, and the policy has no write capabilities anywhere.
- **Two audit devices, different types.** One device is a single point of failure for the whole
  cluster: if Vault cannot write to its only audit sink it blocks requests. Keep at least one
  device on a host or network path independent of the Vault node.
- **Do not disable mlock to make startup warnings go away.** Fix the unit capabilities and disable
  swap; a crash dump or swap page containing unseal material defeats the point of sealing.
- **Lease TTLs are a blast-radius control.** Every mount sets `default_lease_ttl` and
  `max_lease_ttl`; long-lived credentials turn a small leak into a long incident.
- **The dev server is in-memory, local development only.** It is unsealed, plain http and has no
  audit devices; `[FAIL]` lines from `config/check-posture.sh` against a dev server are expected.
- **Snapshots contain the entire Vault state.** Encrypt and store them off-host; a snapshot plus
  unseal keys (or KMS access) is equivalent to the cluster itself.
- **Keep root tokens offline.** Generate root tokens on demand with `vault operator generate-root`,
  revoke them when the task is done, and never put them in CI variables or shell profiles.

## Related

- [policies/hardening-auditor.hcl](policies/hardening-auditor.hcl) — read-only posture-audit policy.
- [config/vault-hardened.hcl](config/vault-hardened.hcl) — annotated hardened server configuration.
- [config/vault.service](config/vault.service) — hardened systemd unit.
- [config/check-posture.sh](config/check-posture.sh) — read-only posture checklist.
- [examples/basic/README.md](examples/basic/README.md) — dev-server tabletop for the checklist.
- [rotate-revoke.md](rotate-revoke.md) — token, certificate and policy rotation/revocation.
- [verify.sh](verify.sh) — read-only verification.
- [../audit/README.md](../audit/README.md) — audit device design and pipeline.
- [../auto-unseal/README.md](../auto-unseal/README.md) — seal choice and KMS-backed auto-unseal.
- [../rekey/README.md](../rekey/README.md) — rotating unseal keys and recovery keys.
- [../plugins/README.md](../plugins/README.md) — plugin directory lockdown and checksum pinning.
- [../telemetry/README.md](../telemetry/README.md) — metrics exposure and alerting.
- [../raft-ha/README.md](../raft-ha/README.md) — multi-node Raft layout.
- [../snapshot-restore/README.md](../snapshot-restore/README.md) — backup and restore drills.
- [../upgrades/README.md](../upgrades/README.md) — planned upgrade procedure.
- [../quotas/README.md](../quotas/README.md) — rate limiting and lease quotas.
- [../runbooks/README.md](../runbooks/README.md) — incident procedures.
- [../../vault-core/README.md](../../vault-core/README.md) — baseline server and policy layout.
- [../../use-cases/README.md](../../use-cases/README.md) — scenario index.
- [../../use-cases/heavy/H1.5-hardening-checklist-as-code.md](../../use-cases/heavy/H1.5-hardening-checklist-as-code.md) — turning this checklist into CI checks.
