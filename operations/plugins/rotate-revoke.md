# plugins — rotation and revocation

Everything in this folder is reversible. This procedure covers rotating the plugin-operator
token, rotating a plugin binary to a new checksum/version, deregistering a withdrawn version,
disabling a plugin mount, and revoking what the walkthrough created.

All values are placeholders. Export `VAULT_ADDR` and a token with `plugin-admin` (or an operator
token) first:

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
export VAULT_TOKEN="<OPERATOR_OR_ROOT_TOKEN>"
```

Version assumption: Vault OSS 1.15+ (versioned plugins since 1.12).

## 1. Rotate the plugin-operator token

The operator token is short-lived by design; rotate it at the end of every change window and
whenever a holder leaves the change.

```bash
# Revoke by value when you created the token in this session:
vault token revoke "<OLD_PLUGIN_OPERATOR_TOKEN>"

# Or revoke by accessor when you only know the accessor
# (auth/token/accessors requires list + sudo):
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<PLUGIN_OPERATOR_ACCESSOR>"

# Re-issue a fresh short-lived operator token.
vault token create \
  -policy=plugin-admin \
  -ttl=30m \
  -display-name=plugin-operator \
  -field=token > /tmp/plugin-operator-token
```

To revoke every token issued through token creation (for example after a script leaked one),
list the token lease prefix first and revoke only the accessors you mean to:

```bash
vault list sys/leases/lookup/auth/token/create/
vault token revoke -accessor "<CompromisedAccessor>"
```

## 2. Rotate a plugin binary to a new checksum and version

A binary change is always a new catalog version. Vault hashes the binary at launch, so an
in-place replacement without re-registration is refused.

```bash
sudo install -o root -g vault -m 0750 ./<plugin-binary-v1.1.0> /opt/vault/plugins/<plugin-name>
PLUGIN_SHA256_V2="$(sha256sum /opt/vault/plugins/<plugin-name> | awk '{print $1}')"

vault plugin register -sha256="${PLUGIN_SHA256_V2}" -version="v1.1.0" secret <plugin-name>
vault plugin reload -plugin=<plugin-name>
vault secrets tune -plugin-version="v1.1.0" <mount-path>/
vault plugin info -version="v1.1.0" secret <plugin-name>
```

- `vault plugin reload` restarts the plugin processes so mounted backends load the new code; add
  `-mounts=<mount-path>` to narrow the reload to one mount.
- `vault secrets tune -plugin-version=...` pins the mount so a later catalog change cannot move
  it.
- **Rollback:** only one binary can occupy `/opt/vault/plugins/<plugin-name>` at a time. To roll
  back, reinstall the previous binary at that path, register its checksum under a new version
  (for example `v1.0.1` or `v1.0.0`), `vault plugin reload -plugin=<plugin-name>`, then
  `vault secrets tune -plugin-version="<ROLLBACK_VERSION>" <mount-path>/`.
- Take a snapshot before a plugin upgrade so a data-shape change can be undone — see
  [`../snapshot-restore/README.md`](../snapshot-restore/README.md).

## 3. Deregister a withdrawn version

Only after every mount is pinned to (and running) the supported version:

```bash
vault plugin deregister -version="v1.0.0" secret <plugin-name>
vault plugin list secret
```

Omitting `-version` removes the entry for the plugin across versions. Built-in plugins cannot be
deregistered.

## 4. Disable a plugin mount and remove its binary

```bash
vault secrets disable <mount-path>/
# For an auth plugin mount instead:
# vault auth disable <auth-path>/

sudo rm -f /opt/vault/plugins/<plugin-name>
vault plugin deregister secret <plugin-name>
```

Disabling a secrets engine mount deletes its configuration and data. Take a snapshot first if
that data must be recoverable.

## 5. Verify

```bash
vault plugin list secret
vault secrets list
vault plugin info -version="v1.1.0" secret <plugin-name> || true
bash verify.sh
```

`verify.sh` is read-only. With an operator/root token it reports `[OK]` for the catalog, the
`plugin-admin` policy and capability probes. A withdrawn plugin should no longer appear in
`vault plugin list secret`, and a disabled mount should no longer appear in `vault secrets list`.

## 6. Revoke the operator token and clean up the dev walkthrough

```bash
# Revoke the operator token using the root or another operator token.
vault token revoke "<PLUGIN_OPERATOR_TOKEN>"
```

If you ran [`examples/basic/README.md`](examples/basic/README.md) against a dev server:

```bash
vault policy delete plugin-admin
rm -f /tmp/plugin-operator-token
unset VAULT_TOKEN VAULT_ADDR
```

Then stop the dev server with `Ctrl+C` in the terminal that is running it. The dev server is
**in-memory, local development only** — stopping it discards everything it held, so no further
cleanup is needed.

## 7. Confirm nothing is left behind

- `vault plugin list secret` shows only the plugins you intend to keep.
- `vault token lookup -accessor "<PLUGIN_OPERATOR_ACCESSOR>"` returns an error (the operator
  token no longer resolves).
- `vault policy list` no longer contains `plugin-admin` if the policy was only for this exercise
  (in a real environment the policy stays and lives in version control).
- `/opt/vault/plugins` contains no binaries for disabled or withdrawn plugins.
