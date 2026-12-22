# Vault Agent — AppRole auto-auth, local cache and template rendering

Edition: Vault OSS (all examples are OSS-only)
Minimum Vault version: 1.15+ (`vault agent`; `template_config.static_secret_render_interval` itself needs Vault 1.8+)

Vault Agent is a client-side daemon that authenticates to Vault for a workload, keeps the
resulting token renewed, caches the tokens and leases it creates, and renders secrets into
files through templates. The workload never talks to Vault or handles a token: it just
reads a file that the agent keeps fresh.

## What it is

A long-running `vault agent` process configured by a single HCL file
([`config/agent.hcl`](config/agent.hcl)) with five cooperating parts:

| Part | Field | What it does here |
| --- | --- | --- |
| Vault client | `vault { address = "https://<VAULT_ADDR>" }` | Connects to Vault with TLS verification on and retries with backoff (`retry.num_retries`). |
| Auto-auth | `auto_auth { method "approle" { ... } }` | Logs in with `auth/approle` using the delivered role_id + secret_id and renews the token until `token_max_ttl`. |
| Sink | `sink "file" { config = { path = "/tmp/vault-agent-token" } }` | Writes the auto-auth token to an owner-only file whenever it is issued or changes. |
| Cache + listener | `cache { use_auto_auth_token = true }`, `listener "tcp" { address = "127.0.0.1:8200" }` | In-memory cache of tokens and leases created through the agent, exposed on loopback. |
| Templates | `template { source = ... destination = ... perms = "0600" }` | Renders Go templates ([`config/app-config.ctmpl`](config/app-config.ctmpl), optional [`config/db-creds.ctmpl`](config/db-creds.ctmpl)) into files. |

Files in this folder:

| File | Purpose |
| --- | --- |
| [`config/agent.hcl`](config/agent.hcl) | Standalone agent config: AppRole auto-auth, file sink, cache, loopback listener, templates, `template_config`, `exit_after_auth`. |
| [`config/app-config.ctmpl`](config/app-config.ctmpl) | Renders KV v2 `secret/data/app/config` into a JSON config file. |
| [`config/db-creds.ctmpl`](config/db-creds.ctmpl) | Optional: renders dynamic `database/creds/app` credentials. |
| [`config/vault-agent.service`](config/vault-agent.service) | Hardened systemd unit that runs the agent with `-log-level=info`. |
| [`policies/approle-login.hcl`](policies/approle-login.hcl) | Login-only policy (`auth/approle/login` create/update). |
| [`policies/app-read-config.hcl`](policies/app-read-config.hcl) | Read-only workload policy for the agent token. |
| [`examples/basic/README.md`](examples/basic/README.md) | End-to-end local walkthrough against an in-memory dev server. |
| [`verify.sh`](verify.sh) | Read-only checks; never prints secret values. |
| [`rotate-revoke.md`](rotate-revoke.md) | Rotation and revocation runbook for every credential the example creates. |

## When to use it / When NOT to use it

Use Vault Agent when:

- a workload runs outside Kubernetes, or inside it without the injector or operator, and
  needs secrets rendered into files that stay current,
- you want a single local login and a local cache that several processes on the same host
  can share through a loopback listener,
- an application can read a file but should never hold a Vault token or a secret_id,
- a job or init container needs a one-shot authenticate-render-exit step
  (`exit_after_auth = true`), or a systemd service needs a supervised process
  (`config/vault-agent.service`).

Do not use Vault Agent when:

- you are on Kubernetes and want injection by annotation ([`../agent-injector/README.md`](../agent-injector/README.md)),
  Kubernetes-native syncing of secrets ([`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md))
  or CSI volume mounts ([`../csi-provider/README.md`](../csi-provider/README.md)) — those wrap the
  same agent concepts for you,
- you only need secrets at deploy time or at `terraform apply` time ([`../terraform/README.md`](../terraform/README.md)),
- the application can natively fetch a short-lived secret from Vault: a direct API call with
  a Kubernetes, JWT or AppRole login is simpler than a file-rendering daemon,
- you would have to store a long-lived token on the host as the only auth option. Prefer
  AppRole with a short `secret_id_ttl`, or an auth method bound to the platform
  ([`../../auth/approle/README.md`](../../auth/approle/README.md)).

## How it works

### Auto-auth and token renewal

`auto_auth` performs one login through the configured method, then keeps the resulting
token alive. For AppRole the method fields are `role_id_file_path` (required),
`secret_id_file_path` (optional when the role sets `bind_secret_id = false`),
`remove_secret_id_file_after_reading` (default **`true`** — the file is deleted after the
first read, so our config sets it to `false` because the delivery tool re-writes the file on
every start) and `secret_id_response_wrapping_path` (for wrapped secret_ids). `mount_path`
defaults to `auth/<type>`.

- The agent renews the token before its `token_ttl` expires; renewal stops when
  `token_max_ttl` is reached, then the agent authenticates again.
- Failed logins are retried with exponential backoff (method-level `min_backoff` 1s,
  `max_backoff` 5m by default; `exit_on_err` defaults to `false`).
- **Auto-auth does not support tokens with a limited number of uses.** The AppRole role
  must therefore set `token_num_uses = 0`; use `token_ttl` and `token_max_ttl` to bound the
  token's lifetime instead.
- With `enable_reauth_on_new_credentials = true` in `auto_auth`, a changed secret_id file
  triggers re-authentication without a restart.

### Sinks

A sink is where the agent writes the current token. The file sink
(`sink "file" { config = { path = "..." } }`) writes the raw token; anything that can read
the file can act as the agent. Options you will meet later: `wrap_ttl` (response-wrap the
token so the consumer must unwrap it with a single-use wrapping token), and
`dh_type = "curve25519"` with `dh_path` (encrypt the token to the sink's public key so the
clear value never touches disk). Sinks are written whenever the token is issued or changes.

### Cache, listener and API proxy

A top-level `cache { ... }` block (even an empty one) enables the in-memory cache, and it
must be accompanied by at least one `template` or `listener` block. The cache stores only
tokens and leases that were **created through the agent**, and it is what templates read
from, so one login serves every render.

```hcl
cache {
  use_auto_auth_token = true
}

listener "tcp" {
  address     = "127.0.0.1:8200"
  tls_disable = true
}
```

- The listener defaults to `127.0.0.1:8200`. With `use_auto_auth_token = true`, requests
  that arrive without a token are forwarded with the auto-auth token attached (leaving the
  token off your local tooling). The newer proxy stanza expresses the same idea as
  `api_proxy { use_auto_auth_token = true }` (or `"force"` to always override a caller's
  token). Use one or the other: `cache.use_auto_auth_token`, `cache.enforce_consistency`
  and `cache.when_inconsistent` exist for backwards compatibility and cannot be combined
  with their `api_proxy` equivalents.
- `tls_disable = true` is only acceptable on loopback. Add `require_request_header = true`
  to require `X-Vault-Request: true` on every call (HTTP 412 otherwise).
- `VAULT_AGENT_ADDR` selects the listener address for local clients, and the cache can be
  cleared through `POST /agent/v1/cache-clear` with `type` one of `request_path`, `lease`,
  `token`, `token_accessor` or `all` plus a matching `value`.
- Stopping the agent stops renewals but does not revoke anything; revoked leases are ended
  explicitly (see [`rotate-revoke.md`](rotate-revoke.md)).

### Templates

Each `template` block has a `source` and a `destination` (both required) plus optional
`perms`, `create_dest_dirs` (default `true`), `backup` (default `true`), `error_on_missing_key`
(default `false`; we set `true` so a typo fails loudly), a deprecated `command` (use
`exec { command = [...] timeout = "30s" }` instead), `contents` for inline templates,
`left_delimiter` / `right_delimiter`, `wait`, and `sandbox_path` (the only directory the
render is allowed to write).

Go template access differs by secret type:

| Secret | Template expression | Values live under |
| --- | --- | --- |
| KV v2 `secret/data/app/config` | `{{ with secret "secret/data/app/config" }}{{ .Data.data.username }}{{ end }}` | `.Data.data.<key>` |
| KV v1 or dynamic `database/creds/app` | `{{ with secret "database/creds/app" }}{{ .Data.username }}{{ .Data.password }}{{ end }}` | `.Data.<key>` |
| PKI issue endpoint | `{{ with pkiCert "pki/issue/web-role" "common_name=app.internal" }}{{ .Data.Cert }}{{ .Data.Key }}{{ .Data.CA }}{{ end }}` | `.Data.Cert`, `.Data.Key`, `.Data.CA` |

`template_config` (at most one block) controls rendering for all templates:
`static_secret_render_interval` (default `5m`, Vault 1.8+) sets how often non-leased KV v2
secrets are re-fetched; `lease_renewal_threshold` (default `0.9`) sets when non-renewable
leased secrets such as dynamic database credentials are re-read relative to their TTL;
renewable leases are renewed at about 2/3 of their lease; `exit_on_retry_failure` (default
`false`) exits non-zero instead of retrying a failed render forever;
`max_connections_per_host` defaults to 10.

For process-supervisor mode, `env_template "VAR" { contents = "..." }` renders into an
environment variable and `exec { command = [...], timeout = "30s" }` on a template runs a
child process with those variables after each render.

### Run modes and logging

- `exit_after_auth = false` (default): stay running and keep renewing/rendering.
  `exit_after_auth = true`: authenticate once, write sinks, render templates, exit 0 — for
  init containers and one-shot systemd units.
- CLI: `vault agent -config=/etc/vault/agent.hcl` (`-config` accepts a file, a directory or
  repeated flags). Logging: `-log-level` (`trace`, `debug`, `info`, `warn`, `error`; default
  `info`; env `VAULT_LOG_LEVEL`), `-log-format` (`standard` or `json`), `-log-file`,
  `-log-rotate-bytes`, `-log-rotate-duration`, `-log-rotate-max-files`. The same settings
  exist as `log_level`, `log_format`, `log_file` in the config file.
- **Precedence is config file < environment variables < CLI flags.** The important trap:
  an exported `VAULT_ADDR` overrides `vault.address`, so pointing it at the agent's own
  listener (`127.0.0.1:8200`) makes the agent proxy to itself. The systemd unit in this
  folder deliberately sets no `VAULT_ADDR`.

## Prerequisites

- Vault 1.15+ with an AppRole auth mount at `auth/approle` and a KV v2 mount at `secret/`
  (the local walkthrough uses `vault server -dev` instead).
- A `vault` CLI 1.15+ on the operator machine and, on the agent host, the `vault` binary at
  `/usr/bin/vault` for the systemd unit.
- For the local walkthrough: `bash`, `sed`, `curl`, `jq` and two free loopback ports
  (`8200` dev server, `8201` agent listener).
- For a real host: a `vault` system user, `/etc/vault` owned by it (mode `0700`), a
  delivered `role-id` and `secret-id` file (mode `0600`), and a CA certificate in
  `vault.ca_cert` if Vault uses a private CA.
- For the optional database template: a configured database secrets engine with a role
  named `app` ([`../../secrets/database/README.md`](../../secrets/database/README.md)).

## Step-by-step walkthrough

The full runnable sequence lives in [`examples/basic/README.md`](examples/basic/README.md).
In short:

1. Start the in-memory dev server (terminal 1) and export `VAULT_ADDR` and `VAULT_TOKEN`
   in terminal 2.
2. `vault auth enable approle`, write both policies with `vault policy write`, and store
   the placeholder config with `vault kv put secret/app/config ...`.
3. `vault write auth/approle/role/app ...` with `token_policies="app-read-config"`,
   `token_ttl="20m"`, `token_max_ttl="1h"`, `token_num_uses=0`, `secret_id_ttl="24h"`,
   `secret_id_num_uses=0`.
4. Write `role-id` and `secret-id` files and create a scratch `WORKDIR`.
5. Rewrite paths and addresses of [`config/agent.hcl`](config/agent.hcl) into `$WORKDIR`
   with `sed` and start `vault agent -config="$WORKDIR/agent.hcl" -log-level=debug`.
6. Read the token metadata, query the cache with `curl -H "X-Vault-Token: ..."` on the
   listener, and probe the agent token's capabilities.
7. Run `bash ../../verify.sh` and then [`rotate-revoke.md`](rotate-revoke.md).

## Verification

[`verify.sh`](verify.sh) is read-only and prints no secret values. It checks:

- `vault status` fields (`initialized`, `sealed`, `version`, `ha_enabled`),
- that the policies `approle-login` and `app-read-config` exist,
- that `approle/` is enabled and shows `auth/approle/role/app` TTL and use-limit fields,
- that `secret/` exists and the metadata of `secret/app/config` (version counters only),
- if the file sink is readable (`AGENT_TOKEN_FILE`, default `/tmp/vault-agent-token`): the
  agent token's `display_name`, `policies`, `ttl`, `renewable` and `num_uses`, plus
  capability probes for `secret/data/app/config`, `secret/metadata/app`, `database/creds/app`
  and `auth/approle/login` (expected: `read`, `list`, `read`, `deny`).

```bash
export VAULT_ADDR="<VAULT_ADDR>"
export VAULT_TOKEN="<OPERATOR_TOKEN>"
bash verify.sh
```

## Rotation and revocation

[`rotate-revoke.md`](rotate-revoke.md) is the runbook. Summary of what rotates and how:

| Credential | Rotate | Revoke |
| --- | --- | --- |
| AppRole secret_id | `vault write -f -field=secret_id auth/approle/role/app/secret-id` into a new file, restart the agent, then destroy old accessors with `auth/approle/role/app/secret-id-accessor/destroy`. | `secret_id_ttl` expiry, or destroy by accessor. |
| AppRole role_id | `vault write auth/approle/role/app/role-id role_id="<NEW_ROLE_ID>"`. | Replacing it invalidates the old value. |
| Agent token | Automatic: auto-auth renews, then re-authenticates at `token_max_ttl`. | Stop the agent first, then `vault token revoke -accessor "<ACCESSOR>"` or `vault token revoke -prefix auth/approle/login/`. |
| Dynamic database leases | Re-read at ~90% of TTL by the template. | `vault lease revoke "<LEASE_ID>"` or `vault lease revoke -prefix database/creds/app`. |
| KV v2 config secret | `vault kv put secret/app/config ...` writes a new version; the agent re-renders within `static_secret_render_interval`. | `vault kv destroy -versions=<VERSION> secret/app/config`. |

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `connection refused` or `no route to host` in agent logs | Vault not reachable from the agent host, or wrong `vault.address` | Check `vault status` from the same host; fix `address`, `ca_cert`, or firewall. |
| `server gave HTTP response to HTTPS client` | `vault.address` uses `https://` against a plain-HTTP server (like the lab dev server) | Use `http://127.0.0.1:8200` only for local loopback; never for real Vault. |
| `invalid role or secret ID` | Wrong role_id/secret_id, secret_id past `secret_id_ttl`, or destroyed | Re-issue the secret_id (rotate-revoke section 2), replace the file, restart the agent. |
| Login fails after a restart | `remove_secret_id_file_after_reading` left at its default `true`, so the file was deleted and never re-delivered | Set it to `false` or re-write the file before each start. |
| Token stops being renewed after a while | `token_max_ttl` reached and re-login fails | Check the secret_id file and role TTLs; `token_num_uses` must be `0`. |
| `bind: address already in use` | Listener port already used (for example by a dev server on 8200) | Move `listener.address` (the lab uses `127.0.0.1:8201`). |
| Agent loops or logs requests to itself | `VAULT_ADDR` exported on the host points at the agent's own listener | `unset VAULT_ADDR`; `vault.address` in the HCL is the source of truth. |
| Template retries forever or destination is missing | Wrong path, policy lacks `read`, or KV v1/v2 mismatch | Use `.Data.data` for KV v2 data paths (`secret/data/...`), `.Data` for dynamic secrets; check `vault token capabilities` with the agent token. |
| Rendered file still shows the old KV value | KV v2 values are non-leased and re-read every `static_secret_render_interval` (5m) | Wait for the interval or restart the agent. |
| Template fails on a missing key | `error_on_missing_key = true` and the key is absent from the secret | Fix the key name in the KV secret or the template. |

## Security notes

- **The file sink is a credential.** Keep its directory `0700` and the file `0600` (the
  systemd unit uses `UMask=0077`). For stricter handling, add `wrap_ttl` to the sink so the
  consumer must unwrap a single-use wrapping token, or encrypt the token to a sink key with
  `dh_type = "curve25519"` and `dh_path`.
- **The listener is loopback-only and plain HTTP.** `tls_disable = true` is defensible only
  on `127.0.0.1`. Any remote listener needs TLS, and `require_request_header = true` is a
  cheap defence against cross-site request tricks.
- **The agent token carries only read policies.** `app-read-config` has no wildcard, no
  write capability and no access to `auth/approle/login`; a leaked rendered file or token
  exposes one config secret, not the ability to mint tokens.
- **Bound token and secret_id lifetimes explicitly.** `token_ttl`, `token_max_ttl`,
  `secret_id_ttl` and `secret_id_num_uses` are set on the role; nothing relies on mount
  defaults, and mounts themselves should set `default_lease_ttl`/`max_lease_ttl`
  ([`../../secrets/kv/README.md`](../../secrets/kv/README.md)).
- **Never put a token in `agent.hcl`.** The agent authenticates with the delivered AppRole
  credentials. Prefer `remove_secret_id_file_after_reading = true` with a delivery tool
  that re-writes the file on every start, or response-wrapped secret_ids
  ([`../../use-cases/mid/M1.12-agent-approle-response-wrapping.md`](../../use-cases/mid/M1.12-agent-approle-response-wrapping.md)).
- **Prefer dynamic secrets.** The optional `db-creds.ctmpl` template renders leased
  database credentials that Vault expires on its own; static KV values should be rotated
  regularly ([`../../secrets/database/README.md`](../../secrets/database/README.md)).
- **Debug logs are noisy.** Use `-log-level=info` (the systemd unit does) and keep `-log-level=debug`
  for short troubleshooting sessions on a development host.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Checks: [`verify.sh`](verify.sh)
- Rotation and revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling integrations: [`../agent-injector/README.md`](../agent-injector/README.md),
  [`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md),
  [`../csi-provider/README.md`](../csi-provider/README.md),
  [`../terraform/README.md`](../terraform/README.md)
- Auth and secrets: [`../../auth/approle/README.md`](../../auth/approle/README.md),
  [`../../secrets/kv/README.md`](../../secrets/kv/README.md),
  [`../../secrets/database/README.md`](../../secrets/database/README.md),
  [`../../vault-core/README.md`](../../vault-core/README.md)
- Operations: [`../../operations/rekey/README.md`](../../operations/rekey/README.md)
- Use cases: [`../../use-cases/mid/M1.1-vault-agent-auto-auth-templates.md`](../../use-cases/mid/M1.1-vault-agent-auto-auth-templates.md),
  [`../../use-cases/mid/M1.12-agent-approle-response-wrapping.md`](../../use-cases/mid/M1.12-agent-approle-response-wrapping.md)
