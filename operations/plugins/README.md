# plugins — registering, pinning and operating external Vault plugins

## What it is

Vault ships a set of built-in secrets engines and auth methods (`kv`, `pki`, `transit`,
`approle`, `userpass`, ...). Everything else is an **external plugin**: a separate binary that
Vault starts as a child process and talks to over a local socket. External plugins use the same
plugin API as built-ins, live in the plugin catalog (`sys/plugins/catalog/<type>/<name>`), and are
enabled on a mount exactly like a built-in engine.

This folder covers the operating routine around external plugins:

- giving Vault a plugin directory (`plugin_directory`) and the memory-locking permissions the
  plugin system expects;
- registering a binary under a **pinned SHA-256 checksum and version**;
- enabling a mount at a specific plugin version and upgrading it deliberately;
- reloading mounted backends after a new binary is registered;
- deregistering versions and retiring binaries.

Scope: **Vault OSS 1.15+**. Versioned plugins (several versions of one plugin registered at the
same time) exist since Vault 1.12; every command below is written for the 1.15+ CLI. Plugin names
and binaries are always placeholders (`<plugin-name>`); this repository does not ship, name or
link to any third-party plugin binary.

## When to use it / When NOT to use it

Use this folder when:

- a built-in engine does not cover the requirement and you have an in-house or vetted external
  plugin binary;
- you need to upgrade a plugin version on a running cluster without rebuilding the cluster;
- you are auditing or cleaning up the plugin catalog (listing, inspecting, deregistering, disabling
  plugin mounts).

Do **not** use this folder when:

- a built-in engine already does the job — every external binary adds an upgrade, supply-chain and
  memory-locking obligation;
- you are still designing the mount layout — start from
  [`../../vault-core/README.md`](../../vault-core/README.md) and only add a plugin when a concrete
  use case requires it;
- you expect the dev server to run external plugins — `vault server -dev` has no `plugin_directory`
  (see [`examples/basic/README.md`](examples/basic/README.md) for what can be inspected on dev).

## How it works

1. **Plugin directory.** The server configuration must set `plugin_directory = "/opt/vault/plugins"`
   (see [`config/plugin-directory.hcl`](config/plugin-directory.hcl)). Without it Vault refuses to
   run external plugins. Vault expects the binary at `<plugin_directory>/<command>`; the catalog
   `command` field defaults to the plugin name.
2. **Catalog entry.** Registering a plugin writes a catalog entry at
   `sys/plugins/catalog/<type>/<name>` (`secret`, `auth`, `database`) holding the name, version,
   SHA-256, command and optional args/env. Built-in plugins appear in the catalog too, with
   `builtin: true` — that is why `vault plugin list secret` shows `kv`, `pki`, `transit`, ... on a
   fresh server.
3. **Checksum pinning.** Every time Vault launches an external plugin it hashes the binary and
   compares it to the registered SHA-256. If the binary changed without a new registration, the
   plugin fails to launch. A binary update is therefore always a two-step change: place the new
   binary, then register its checksum under a new version.
4. **Memory locking.** External plugins run as child processes of Vault and inherit its
   memory-locking expectations. Keep `disable_mlock = false` (the default) and give the service
   `CAP_IPC_LOCK` plus `LimitMEMLOCK=infinity` — the hardened unit in
   [`../hardening/config/vault.service`](../hardening/config/vault.service) does this.
5. **Versioned registration.** Several versions of one plugin can coexist in the catalog. A mount
   can be pinned with `vault secrets tune -plugin-version=...`, otherwise it follows the default
   version selection. Pinning makes upgrades explicit.
6. **Reload.** After registering a new version, reload the plugin processes so mounted backends
   restart on the new code (`vault plugin reload -plugin=<plugin-name>`), then pin the mount to the
   new version. Reload is in-place; it does not unmount or wipe data.
7. **Access control.** The catalog write, read and delete endpoints are root-protected: Vault
   requires `sudo` in addition to the path capability. Listing is not. The `plugin-admin` policy in
   [`policies/plugin-admin.hcl`](policies/plugin-admin.hcl) captures exactly that split.

| CLI | API endpoint | Capability on `sys/plugins/catalog/*` |
| --- | --- | --- |
| `vault plugin list <type>` | `LIST /sys/plugins/catalog/<type>` | `list` |
| `vault plugin info <type> <name>` | `GET /sys/plugins/catalog/<type>/<name>` | `read` + `sudo` |
| `vault plugin register ...` | `POST /sys/plugins/catalog/<type>/<name>` | `update` (or `create`) + `sudo` |
| `vault plugin deregister <type> <name>` | `DELETE /sys/plugins/catalog/<type>/<name>` | `delete` + `sudo` |
| `vault plugin reload -plugin=<name>` | `PUT /sys/plugins/reload/backend` | `update` + `sudo` on `sys/plugins/reload/*` |

## Prerequisites

- Vault OSS **1.15 or newer**, unsealed, with a Raft or other durable storage backend.
- An operator token that can write policies, and the `plugin-admin` policy written from
  [`policies/plugin-admin.hcl`](policies/plugin-admin.hcl):
  `vault policy write plugin-admin ./policies/plugin-admin.hcl`.
- A server configuration that sets `plugin_directory` and keeps `disable_mlock = false`; a
  **restart** of `vault` is required after changing `plugin_directory`.
- The plugin binary, built for the same OS/architecture as the Vault server and against a
  compatible Vault SDK version, installed as `<plugin_directory>/<plugin-name>` with mode `0750`
  and owner `root:vault`.
- `sha256sum` (coreutils) or `shasum` on the machine that computes the checksum.

## Step-by-step walkthrough

1. **Configure the server.** Merge the settings from
   [`config/plugin-directory.hcl`](config/plugin-directory.hcl) into `/etc/vault/vault.hcl`, create
   the directory, and restart Vault:

   ```bash
   sudo install -d -o root -g vault -m 0750 /opt/vault/plugins
   sudo systemctl restart vault
   ```

2. **Place the binary.** The vault OS user must be able to read and execute it, nobody else may
   modify it:

   ```bash
   sudo install -o root -g vault -m 0750 ./<plugin-binary> /opt/vault/plugins/<plugin-name>
   ```

3. **Register it with a pinned checksum and version.** Either run
   [`config/register-plugin.sh`](config/register-plugin.sh) (edit the placeholders at the top) or
   do the same by hand:

   ```bash
   export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
   export VAULT_TOKEN="<PLUGIN_ADMIN_TOKEN>"
   PLUGIN_SHA256="$(sha256sum /opt/vault/plugins/<plugin-name> | awk '{print $1}')"
   vault plugin register -sha256="${PLUGIN_SHA256}" -version="v1.0.0" secret <plugin-name>
   vault plugin info secret <plugin-name>
   vault plugin list secret
   ```

4. **Enable a mount at the pinned version.** Every mount sets explicit lease TTLs:

   ```bash
   vault secrets enable -path=<mount-path> -plugin-name=<plugin-name> -version="v1.0.0" plugin
   vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h <mount-path>/
   vault secrets list -detailed
   ```

   For an auth plugin the shape is the same:
   `vault auth enable -path=<auth-path> -plugin-name=<plugin-name> -version="v1.0.0" plugin`.

5. **Upgrade to a new version deliberately.** Install the new binary, compute the new checksum,
   register the new version, reload the plugin processes, then pin the mount:

   ```bash
   sudo install -o root -g vault -m 0750 ./<plugin-binary-v1.1.0> /opt/vault/plugins/<plugin-name>
   PLUGIN_SHA256_V2="$(sha256sum /opt/vault/plugins/<plugin-name> | awk '{print $1}')"
   vault plugin register -sha256="${PLUGIN_SHA256_V2}" -version="v1.1.0" secret <plugin-name>
   vault plugin reload -plugin=<plugin-name>
   vault secrets tune -plugin-version="v1.1.0" <mount-path>/
   vault plugin info -version="v1.1.0" secret <plugin-name>
   ```

   Narrow a reload to one mount with `vault plugin reload -plugin=<plugin-name> -mounts=<mount-path>`
   when several mounts share the plugin.

6. **Deregister versions you no longer run**, and disable mounts you no longer need:

   ```bash
   vault plugin deregister -version="v1.0.0" secret <plugin-name>
   vault plugin list secret
   ```

7. **On the dev server.** `vault server -dev` runs in-memory with no `plugin_directory`, so steps
   1–6 that touch external binaries cannot be exercised there. Use
   [`examples/basic/README.md`](examples/basic/README.md) to inspect the built-in catalog, write the
   `plugin-admin` policy and probe the capabilities of a scoped operator token against a dev
   server (in-memory, local development only). After any change in a real environment, run the
   read-only [`verify.sh`](verify.sh).

## Verification

Run the read-only check script with `VAULT_ADDR` exported and a token that holds `plugin-admin` (or
an operator token):

```bash
bash verify.sh
```

It prints `[OK]` / `[FAIL]` lines for:

- server initialized and unsealed, plus the catalog list endpoints (`secret`, `auth`, `database`);
- presence of the built-in `kv` plugin and of the `plugin-admin` policy;
- whether the current token can read `sys/plugins/catalog/*` and update `sys/plugins/reload/*`
  (capability probes, no writes).

Manual spot checks that never print secrets:

```bash
vault plugin list secret
vault plugin info secret <plugin-name>
vault token capabilities sys/plugins/catalog/secret/<plugin-name>
vault token capabilities sys/plugins/reload/backend
```

## Rotation and revocation

[`rotate-revoke.md`](rotate-revoke.md) walks through the full routine: rotating the plugin-operator
token, re-registering a binary under a new checksum and version, reloading and pinning the mount,
deregistering a withdrawn version and removing its binary, and revoking what the walkthrough
created. The short version:

- **Operator token:** short TTL (30 minutes or less), revoked and re-issued after every plugin
  change; `plugin-admin` is deliberately narrow but it is still sudo-capable.
- **Binary:** a changed binary is a new version (`vault plugin register -sha256=... -version=...`),
  never an in-place overwrite without re-registration — the checksum check will block the launch.
- **Withdrawn version:** pin the mount to the supported version, reload, `vault plugin deregister`,
  remove the binary from `plugin_directory`.
- **Retired mount:** `vault secrets disable <mount-path>/` (or `vault auth disable <auth-path>/`)
  and remove the plugin only after the mount is gone.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault secrets enable ... plugin` fails with a message that the plugin is not in the catalog | `plugin_directory` not set, or the plugin was never registered (or registered under another type/version) | Set `plugin_directory` and restart Vault; register with `vault plugin register`; compare with `vault plugin list <type>` |
| Register, `plugin info` or deregister returns `Code: 403` / `permission denied` | Token lacks `sudo` on `sys/plugins/catalog/*` (root-protected endpoints) | Use the `plugin-admin` policy or an operator token; confirm with `vault token capabilities sys/plugins/catalog/secret/<plugin-name>` |
| Mount fails to start with an error mentioning a checksum mismatch | Binary was replaced or rebuilt after registration | Recompute `sha256sum` and register the new checksum under a new version, then reload |
| `vault plugin reload` is denied, or a mount keeps running the old code | Token lacks `sudo`/`update` on `sys/plugins/reload/*`; or the mount is pinned to the old version | Grant the policy; register the new version, run `vault plugin reload -plugin=<plugin-name>`, then `vault secrets tune -plugin-version=... <mount-path>/` |
| External plugin exits immediately or Vault reports it could not create the plugin process | Wrong architecture/build, missing execute permission, wrong owner, or memory locking unavailable | Check `0750 root:vault` on the binary, verify OS/architecture match, inspect the Vault service log, and confirm `disable_mlock = false` with `CAP_IPC_LOCK` / `LimitMEMLOCK=infinity` |
| `vault secrets enable` complains about lease TTLs or defaults look wrong | Mount created without explicit TTLs | `vault secrets tune -default-lease-ttl=<DURATION> -max-lease-ttl=<DURATION> <mount-path>/` |
| Deregistering a built-in plugin is refused | Built-ins are compiled into Vault and cannot be removed from the catalog | Nothing to fix — leave built-ins alone; only external entries can be deregistered |

## Security notes

- An external plugin runs as a child process of Vault with Vault's OS identity and full use of
  Vault's storage API. It is effectively inside the trust boundary: only place binaries you built
  or reviewed in `plugin_directory`, and keep that directory `root:vault 0750` so the `vault` user
  cannot overwrite binaries.
- Plugin signing and signature verification is a **Vault Enterprise** feature; in Vault OSS the
  SHA-256 pin stored in the catalog plus filesystem ownership are the integrity control, so
  re-register whenever a binary changes and deregister versions you have withdrawn.
- Prefer pinning mounts to a version (`vault secrets tune -plugin-version=...`) so registering a
  new catalog version never silently changes what a mount runs.
- Treat `plugin-admin` as a privileged policy: it can register arbitrary code that Vault will
  execute. Use a short-lived operator token, never attach it to applications, and alert on catalog
  changes in your audit pipeline.
- Keep `disable_mlock = false`; disabling memory locking to make a plugin start is a finding, not
  a fix. Fix the service capabilities instead.
- Plugin upgrades belong in a change window with a snapshot taken first — see
  [`../snapshot-restore/README.md`](../snapshot-restore/README.md) and
  [`../upgrades/README.md`](../upgrades/README.md).

## Related

- [policies/plugin-admin.hcl](policies/plugin-admin.hcl) — least-privilege plugin operator policy.
- [config/plugin-directory.hcl](config/plugin-directory.hcl) — server configuration snippet.
- [config/register-plugin.sh](config/register-plugin.sh) — checksum-and-register helper.
- [examples/basic/README.md](examples/basic/README.md) — dev-server walkthrough and external-binary steps.
- [rotate-revoke.md](rotate-revoke.md) — token, plugin-version and mount rotation/revocation.
- [verify.sh](verify.sh) — read-only verification.
- [../hardening/README.md](../hardening/README.md) — hardened service unit with `CAP_IPC_LOCK`, audit and TLS.
- [../upgrades/README.md](../upgrades/README.md) — planned upgrade procedure around plugin versions.
- [../telemetry/README.md](../telemetry/README.md) — metrics that surface plugin process health.
- [../audit/README.md](../audit/README.md) — capturing catalog changes in audit logs.
- [../runbooks/README.md](../runbooks/README.md) — incident procedures.
- [../../vault-core/README.md](../../vault-core/README.md) — baseline server and policy layout.
- [../../use-cases/README.md](../../use-cases/README.md) — scenario index.
- [../../use-cases/heavy/H1.3-policy-as-code-ci.md](../../use-cases/heavy/H1.3-policy-as-code-ci.md) — keeping `plugin-admin` in version control.
