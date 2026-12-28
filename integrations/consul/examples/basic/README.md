# Basic example — Vault with Consul as storage backend and service registry

This walkthrough starts a local **Consul dev agent** and a local **Vault server** configured with `storage "consul"`, initialises Vault, stores a placeholder KV v2 secret, and shows the Consul side: the auto-registered `vault` service and the `vault/` key prefix.

> **Local development only.** `consul agent -dev` and `vault server -config=config/vault-consul-dev.hcl` both keep all state in memory on loopback. Nothing here is suitable for production, and all data disappears when the processes stop.
>
> This example does **not** use `vault server -dev`: dev mode always uses in-memory storage and ignores `storage "consul"`. The lab config in `config/vault-consul-dev.hcl` is the substitute.

## Prerequisites

- `consul` CLI and agent 1.4+ on `PATH` (older versions use different ACL syntax; the lab itself runs with ACLs off).
- `vault` CLI on `PATH` (any supported version).
- Two free terminals plus a third shell for commands; loopback ports `8500`, `8200` and `8201` unused.
- `jq` is optional (not required by these steps).
- Run every command from `integrations/consul/` unless a step says otherwise.

## Step 1 — Start a local Consul dev agent (terminal 1)

```bash
consul agent -dev
```

This runs a single in-memory Consul server with the HTTP API on `127.0.0.1:8500` and ACLs disabled (local development only). Leave the process running and watch its log for `agent: Synced node info`.

## Step 2 — Start Vault with the Consul storage config (terminal 2)

In a second terminal, from `integrations/consul/`:

```bash
vault server -config=config/vault-consul-dev.hcl
```

The config (`../../config/vault-consul-dev.hcl` relative to this page) points `storage "consul"` at `127.0.0.1:8500` with `path = "vault/"`, serves the API on `http://127.0.0.1:8200`, and sets `api_addr` / `cluster_addr`. Expect log lines mentioning `Storage: consul` and `bound address: 127.0.0.1:8200`. Leave it running.

## Step 3 — Initialise and unseal Vault (terminal 3)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
vault operator init -key-shares=1 -key-threshold=1
```

The command prints one **Unseal Key** and the **Initial Root Token**. Copy them straight into your password manager; the placeholders below stand in for them. Never paste real values into a file in this repository.

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
vault operator unseal "<UNSEAL_KEY>"
```

`vault operator unseal` returns a table where `Sealed` is `false`. The root token is used only for the administrative steps below; the application gets its own short-lived token in Step 5.

## Step 4 — Enable KV v2 with explicit lease TTLs and write a placeholder secret

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/app/config username="<DB_USERNAME>" password="<DB_PASSWORD>"
```

`<DB_USERNAME>` and `<DB_PASSWORD>` are placeholders — substitute values from your local password manager. The tune step records explicit `default_lease_ttl` and `max_lease_ttl` on the mount.

## Step 5 — Write the Vault policy and mint a short-lived application token

```bash
vault policy write app-read-config policies/app-read-config.hcl
vault token create -policy=app-read-config -ttl=15m -display-name=app-config-reader
```

The policy file is a **Vault policy** (read-only on `secret/data/app/config` and its metadata). The token output shows the token value once — store it as `<APP_TOKEN>` in your password manager and note the `accessor` value, which is what you use to revoke it later. Never commit either value.

Optional: confirm what the policy allows, without using the token for anything else:

```bash
vault token capabilities "<APP_TOKEN>" secret/data/app/config
# expect: read
vault token capabilities "<APP_TOKEN>" secret/data/other
# expect: deny
```

## Step 6 — Look at Consul: service registration and storage keys

```bash
vault status
consul catalog services
consul kv get -keys vault/ | head -n 10
```

- `vault status` shows `Sealed false` and `Storage Type consul`.
- `consul catalog services` lists a `vault` entry: Vault registered itself in Consul because its storage backend is Consul. Its health check follows the seal status, so it turns critical while Vault is sealed.
- `consul kv get -keys vault/` prints key **names** under the `vault/` prefix. Those values are Vault's barrier ciphertext — never readable directly from Consul.

If you want to see the health check flip, restart Vault (stop terminal 2 with Ctrl-C and start it again): Vault comes back sealed, `consul catalog services` still lists `vault`, and the registered check reports the instance as unhealthy until you unseal it again.

## Step 7 — Verify

From `integrations/consul/` run the read-only check script:

```bash
bash verify.sh
```

(That is the same script as [`../../verify.sh`](../../verify.sh); run it from `examples/basic/` as `bash ../../verify.sh` if you prefer.) It checks that Vault is initialised and unsealed, that the storage type is `consul`, that the KV mount, policy and secret metadata exist, and — when `consul` is on `PATH` — that the `vault` service and the `vault/` prefix exist in Consul. Expected output ends with `RESULT: all checks passed`.

## Step 8 — Rotate, revoke or tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md) for the full procedures: rotating the Consul ACL token and TLS certificates on a real cluster, revoking Vault tokens and leases, disabling the mount and deleting policies.

Quick local teardown:

```bash
# Revoke the application token by accessor (safe to run any time):
vault token revoke -accessor <APP_TOKEN_ACCESSOR>
# Stop Vault (Ctrl-C in terminal 2) and then Consul (Ctrl-C in terminal 1).
# State was in memory only; nothing is left behind.
```

## What just happened

- **Vault stored ciphertext, not secrets, in Consul.** The KV value written with `vault kv put` was encrypted by Vault's barrier and only then written under `vault/` in Consul. Consul operators and Consul backups never see plaintext.
- **Service registration came for free.** With `storage "consul"`, Vault registers itself as service `vault` and ties the registered health check to its seal status, so load balancers and Consul DNS (`active.vault.service.consul`) can find the active node without any extra agent configuration.
- **Blast radius is bounded on the Vault side.** The application policy grants only `read` on one KV v2 data path and its metadata, and the token was minted with `-ttl=15m`, so a leaked token stops working within 15 minutes and can never write or delete.
- **The Consul side has a much larger blast radius.** On a real cluster the Consul ACL token Vault uses is powerful: it can rewrite or wipe `vault/`. That is why `config/consul-vault-policy.hcl` scopes it to the `vault/` prefix, the `vault` service and sessions only, why the token should come from `CONSUL_HTTP_TOKEN` rather than disk, and why it should be rotated regularly as described in `rotate-revoke.md`.
- **Production differs from this lab in three ways:** TLS on the Vault listener (`config/vault-consul.hcl`), TLS plus ACLs on Consul (`scheme = "https"`, `tls_ca_file`, and a token from `config/consul-vault-policy.hcl`), and multiple Vault nodes with reachable `api_addr` / `cluster_addr` values.

## Next steps

- Read [`../../README.md`](../../README.md) for the Consul-versus-integrated-storage trade-off.
- See [`../../../monitoring/README.md`](../../../monitoring/README.md) to scrape Vault telemetry with Prometheus.
- See [`../../../hcp-vault/README.md`](../../../hcp-vault/README.md) if you would rather not operate the storage layer yourself.
