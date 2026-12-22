# plugins — basic example: inspect the plugin catalog and scope a plugin operator

This walkthrough uses a **dev server (in-memory, local development only)** to inspect the built-in
plugin catalog, write the `plugin-admin` policy, and prove that a short-lived operator token gets
exactly the plugin-catalog capabilities it needs — no more. External plugin binaries cannot be
loaded into a dev server because it starts without a `plugin_directory`; the external-binary
sequence is listed in step 7 as commands to run on a server configured per
[`../../config/plugin-directory.hcl`](../../config/plugin-directory.hcl).

## Prerequisites

- Vault CLI 1.15+ (`vault version`) and `bash`.
- Nothing else is contacted: the dev server listens on loopback and stores everything in memory.
- All tokens and names below are placeholders (`<ROOT_TOKEN>`, `<plugin-name>`, `<mount-path>`).

## Steps

### 1. Start the dev server (terminal A)

```bash
vault server -dev \
  -dev-root-token-id="<ROOT_TOKEN>" \
  -dev-listen-address="127.0.0.1:8200"
```

`-dev` is an **in-memory, local development only** server: it is unsealed at startup, uses a
non-durable backend, and everything disappears when the process exits. Never point a dev server at
real data.

### 2. Point the CLI at it (terminal B)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status
```

Expect `Initialized true`, `Sealed false`, and a version of 1.15 or newer.

### 3. Inspect the built-in plugin catalog

```bash
vault plugin list secret
vault plugin list auth
vault plugin list database
vault plugin info secret kv
```

`vault plugin list secret` prints the built-in secrets engines (`kv`, `pki`, `transit`, `ssh`,
`totp`, ...) with their versions. `vault plugin info secret kv` shows the catalog entry with
`builtin true` and no external binary. Built-ins are compiled into Vault; only external entries can
be registered or deregistered.

### 4. Write the policy and issue a short-lived operator token

```bash
vault policy write plugin-admin ../../policies/plugin-admin.hcl
vault token create \
  -policy=plugin-admin \
  -ttl=30m \
  -display-name=plugin-operator \
  -field=token > /tmp/plugin-operator-token
export VAULT_TOKEN="$(cat /tmp/plugin-operator-token)"
```

The token has a 30-minute TTL and only the `plugin-admin` policy:
`list` on `sys/plugins/catalog`, plus `create/read/update/delete/list/sudo` on
`sys/plugins/catalog/*` and `read/update/sudo` on `sys/plugins/reload/*`. Every write in this
example uses placeholders; the operator token is only ever read from the file into `VAULT_TOKEN`.

### 5. Probe what the operator token can do

```bash
vault token capabilities sys/plugins/catalog
vault token capabilities sys/plugins/catalog/secret/<plugin-name>
vault token capabilities sys/plugins/reload/backend
```

Expected output:

- `sys/plugins/catalog` → `list`
- `sys/plugins/catalog/secret/<plugin-name>` → `create,delete,list,read,sudo,update`
- `sys/plugins/reload/backend` → `read,sudo,update`

### 6. Use the catalog with the scoped token and confirm the limits

```bash
vault plugin list secret
vault plugin info secret kv
vault policy list
```

The first two succeed (listing and inspecting are what the policy is for; `info` exercises the
`sudo` grant). `vault policy list` fails with `Code: 403` / `permission denied` — that is the
least-privilege boundary working as intended: a plugin operator cannot read policies, secrets or
auth methods.

### 7. External-binary sequence (non-dev server only)

Run these on a Vault server that has been configured with `plugin_directory` (see
[`../../config/plugin-directory.hcl`](../../config/plugin-directory.hcl) and
[`../../../hardening/config/vault.service`](../../../hardening/config/vault.service) for the
`CAP_IPC_LOCK` / `LimitMEMLOCK` settings) — not against the dev server. Replace placeholders
first, and keep `VAULT_ADDR` pointed at that server with the operator token exported.

```bash
# 1. Place the binary (root-owned, readable/executable by the vault group).
sudo install -o root -g vault -m 0750 ./<plugin-binary> /opt/vault/plugins/<plugin-name>

# 2. Hash and register it under a pinned version (or run ../../config/register-plugin.sh).
PLUGIN_SHA256="$(sha256sum /opt/vault/plugins/<plugin-name> | awk '{print $1}')"
vault plugin register -sha256="${PLUGIN_SHA256}" -version="v1.0.0" secret <plugin-name>
vault plugin info secret <plugin-name>

# 3. Enable a mount pinned to that version, with explicit lease TTLs.
vault secrets enable -path=<mount-path> -plugin-name=<plugin-name> -version="v1.0.0" plugin
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h <mount-path>/

# 4. Upgrade later: new binary, new checksum, new version, reload, pin.
#    vault plugin register -sha256="<PLUGIN_SHA256_V2>" -version="v1.1.0" secret <plugin-name>
#    vault plugin reload -plugin=<plugin-name>
#    vault secrets tune -plugin-version="v1.1.0" <mount-path>/
```

Every step above maps to a capability in `plugin-admin`: register/read/deregister need `sudo` on
`sys/plugins/catalog/*`, reload needs `sudo` + `update` on `sys/plugins/reload/*`.

### 8. Verify (read-only)

Switch back to the root token for the fullest output, then run the verification script:

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
bash ../../verify.sh
```

Read [`../../verify.sh`](../../verify.sh) first if you like: it only lists catalog entries, checks
that the `plugin-admin` policy exists, and probes capabilities. It prints `[OK]` / `[FAIL]` lines
and exits non-zero if a required check fails.

### 9. Clean up

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md) to revoke the operator token, delete the
`plugin-admin` policy if this was a throwaway exercise, and stop the dev server.

If a check fails, the [Troubleshooting table](../../README.md#troubleshooting) in the topic README
covers the common causes (usually a missing `sudo` capability or a checksum mismatch after a binary
change).

## What just happened

- **The catalog is the source of truth for plugins.** Everything Vault can run — built-in or
  external — has an entry under `sys/plugins/catalog/<type>/<name>`. The dev server shows the
  built-in entries; a production server adds external entries you register.
- **External plugins are opt-in twice.** Setting `plugin_directory` lets Vault look for binaries;
  registering a checksum-and-version entry lets it run a specific one. Changing a binary without
  re-registering it makes Vault refuse to start it, which is why the checksum is the integrity pin
  in OSS.
- **`sudo` is not decorative.** Vault marks catalog write, read and delete endpoints (and plugin
  reload) as root-protected, so the policy grants `sudo` on exactly those two path families and
  nothing else. Listing the catalog needs only `list`.
- **Pinning a mount to a version makes upgrades a decision, not an accident.** Registering a new
  catalog version does not change a running mount until you reload and tune it.
- **The operator token is disposable.** Short TTL, narrow policy, revoked at the end of the change
  window; the dev server keeps everything in memory, so nothing outlives the process.

## Related

- [`../../README.md`](../../README.md) — plugins topic overview and troubleshooting.
- [`../../policies/plugin-admin.hcl`](../../policies/plugin-admin.hcl) — the policy written above.
- [`../../config/plugin-directory.hcl`](../../config/plugin-directory.hcl) — server settings and directory permissions.
- [`../../config/register-plugin.sh`](../../config/register-plugin.sh) — checksum-and-register helper.
- [`../../verify.sh`](../../verify.sh) — read-only verification.
- [`../../rotate-revoke.md`](../../rotate-revoke.md) — rotation and revocation routine.
- [`../../../hardening/README.md`](../../../hardening/README.md) — service unit capabilities and hardening checklist.
- [`../../../../use-cases/README.md`](../../../../use-cases/README.md) — scenario index.
