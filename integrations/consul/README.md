# Consul integration — Consul as Vault's storage backend and service registry

**Edition:** Vault OSS and Vault Enterprise · **Minimum Vault version:** any supported release for `storage "consul"`; Vault 1.4.0+ if you use the optional `service_registration "consul"` stanza · **Consul:** 1.4+ for the ACL policy syntax shown in `config/consul-vault-policy.hcl`.

> **Two HCL dialects live in this folder — do not mix them up.**
> `config/consul-vault-policy.hcl` is a **Consul ACL policy**. It authorises the Vault *server* to read and write its own data in Consul.
> `policies/app-read-config.hcl` is a **Vault policy**. It authorises an *application* to read one KV v2 secret from Vault.
> They are evaluated by different products and are not interchangeable.

## What it is

This folder shows how to run Vault with **Consul as its storage backend** and, at the same time, have Vault **register itself as a Consul service** so that clients and load balancers can discover the active Vault node.

Vault encrypts every value with its barrier before it reaches storage. Consul therefore only ever holds ciphertext under a key prefix (for example `vault/`), plus a small amount of lock and service-registration metadata. Consul is not a place where Vault secrets can be read in plaintext.

Files in this folder:

| File | Purpose |
| --- | --- |
| `config/vault-consul.hcl` | Production-shaped Vault server config: TLS listener, Consul storage over TLS-ready settings, `api_addr` / `cluster_addr`, telemetry. |
| `config/vault-consul-dev.hcl` | Loopback-only lab config used by the walkthrough (plain HTTP listener, no Consul ACLs). |
| `config/consul-vault-policy.hcl` | Consul ACL policy for the Consul token Vault uses. |
| `policies/app-read-config.hcl` | Vault policy granting read-only access to `secret/data/app/config`. |
| `examples/basic/README.md` | Ordered, runnable lab walkthrough (local Consul dev agent + Vault server). |
| `verify.sh` | Read-only checks: Vault status, storage type, Consul catalog and KV keys. |
| `rotate-revoke.md` | Rotate the Consul ACL token and TLS certificates, revoke Vault tokens and leases, tear down. |

## When to use it

- You already operate Consul (service catalog, service mesh or shared platform) and want Vault to reuse that control plane instead of introducing another stateful system.
- You want Vault nodes to be discoverable through Consul DNS or the Consul catalog, for example `active.vault.service.consul`.
- Your platform team already has runbooks, monitoring and backups for Consul.
- You need Vault's HA lock to live in Consul sessions (for example because you already run Consul in the same datacenters).

## When NOT to use it

- **New deployments without an existing Consul footprint.** Vault's built-in integrated storage (Raft) has no external dependency and is the recommended default — see [operations/raft-ha](../../operations/raft-ha/README.md).
- **Consul Dataplane-only environments.** Consul 1.14+ on Kubernetes can run without client agents (Consul Dataplane), but Vault's Consul storage needs a Consul agent or server endpoint it can talk to; Consul Dataplane is not supported for Vault storage. Use integrated storage instead.
- **You want a fully managed control plane.** Use HCP Vault Dedicated — see [../hcp-vault/README.md](../hcp-vault/README.md).
- **You only want service discovery without Consul as storage.** Keep integrated storage and add the `service_registration "consul"` stanza (Vault 1.4.0+) instead; see the notes in `config/vault-consul.hcl`.

## How it works

```text
                    +--------------------------------------+
   operator  -----> |  Vault node  (listener :8200, TLS)   |
   vault CLI        |  barrier: encrypt / decrypt          |
                    |  api_addr / cluster_addr             |
                    +----+----------------------------+----+
                         |  storage "consul"          |  auto-registers service "vault"
                         |  (ACL token, HTTPS)        |  (health check = seal status)
                         v                            v
                    +--------------------------------------+
                    |  Consul servers  (:8500)             |
                    |  KV  vault/*        (ciphertext)     |
                    |  sessions           (HA lock)        |
                    |  catalog            (service "vault")|
                    +--------------------------------------+
```

1. Vault starts and reads the `storage "consul"` stanza. It authenticates to Consul with the ACL token taken from the `token` parameter or, preferably, from the `CONSUL_HTTP_TOKEN` environment variable.
2. Vault reads and writes its barrier-encrypted data under `path` (default `vault/`). Consul stores opaque bytes; the plaintext never leaves the Vault process.
3. For high availability, each Vault node tries to acquire a lock through a Consul session (`session_ttl`, `lock_wait_time`). The lock holder becomes the active node.
4. Because the storage backend is Consul, Vault automatically registers itself in the Consul catalog as service `vault` (rename with `service = "<name>"`). The registered health check reports the node unhealthy while it is sealed.
5. Standby nodes forward client requests to the active node using `api_addr`; Vault nodes talk to each other over `cluster_addr`. Both must be reachable when you run more than one node.
6. Consul DNS exposes `vault.service.consul` (all instances), `active.vault.service.consul` (the active node) and `standby.vault.service.consul` (standby nodes) when Consul DNS is enabled.

### `storage "consul"` parameters used here

| Parameter | Value in this folder | Notes |
| --- | --- | --- |
| `address` | `127.0.0.1:8500` | Host:port of a Consul agent or server; no scheme in this field. |
| `path` | `vault/` | Key prefix Vault owns. Must match the `key_prefix` in the Consul ACL policy. |
| `scheme` | `http` (lab) / `https` (production) | Selects plain HTTP or TLS. |
| `token` | `"<CONSUL_ACL_TOKEN>"` | Consul ACL token. Prefer `CONSUL_HTTP_TOKEN` so the value is not on disk. |
| `service` | `vault` | Name Vault registers in the Consul catalog. |
| `session_ttl` | `15s` | Consul session TTL used for the HA lock. |
| `lock_wait_time` | `15s` | How long a node waits to acquire the lock. |
| `check_timeout` | `5s` | Timeout for Consul health check requests. |
| `max_parallel` | `128` | Maximum parallel Consul operations. |
| `tls_ca_file`, `tls_cert_file`, `tls_key_file`, `tls_min_version` | production only | Client-side TLS settings for the connection to Consul (`tls_min_version` default `tls12`). |

> **Not fields of `storage "consul"`:** there is no `tls_disable` and no `disable_clustering` parameter in this stanza. To disable TLS for a local lab, use `scheme = "http"`. TLS verification can only be relaxed with `tls_skip_verify = true`, which you should not do outside throwaway labs.

### Consul or integrated storage (Raft)?

| Concern | Consul storage | Integrated storage (Raft) |
| --- | --- | --- |
| Extra infrastructure | Needs a Consul cluster (servers + agents) to be highly available | None — Vault nodes form their own cluster |
| Service discovery | Built in: Vault auto-registers as a Consul service | Not included; use a separate registry or the Vault API |
| HA lock | Consul sessions | Raft leader election |
| Backups | Back up the Consul KV prefix *and* the Vault snapshot | `vault operator raft snapshot save` |
| Operations you inherit | Consul upgrades, ACLs, TLS, gossip encryption, sessions | Vault-only upgrade and snapshot runbooks |
| Good fit when | Consul is already a platform standard | You are starting fresh or want the fewest moving parts |

HashiCorp publishes a separate migration guide, *Migrate from Consul storage to integrated storage*, in the Vault documentation under `vault/docs/concepts/integrated-storage/migrate-consul-storage`. This repository keeps all links relative, so it is named here rather than linked.

## Prerequisites

- **Vault:** any supported version. `service_registration "consul"` (if you choose to use it) requires Vault 1.4.0+.
- **Consul:** 1.4+ for the ACL policy syntax in `config/consul-vault-policy.hcl`. On a production cluster, ACLs and TLS should already be enabled.
- **Lab walkthrough:** `consul` and `vault` binaries on `PATH`, two terminals, ports `8500` (Consul HTTP), `8200` (Vault API) and `8201` (Vault cluster) free on loopback. `jq` is optional.
- **Dev server is not enough:** `vault server -dev` always uses in-memory storage and cannot load `storage "consul"`. The walkthrough therefore runs `vault server -config=...` against a local Consul dev agent (both are in-memory, local development only).
- **Production only:** TLS certificates for the Vault listener and for Consul, `api_addr` and `cluster_addr` values that every Vault node can reach, and a Consul ACL token created from `config/consul-vault-policy.hcl`.

## Step-by-step walkthrough

The full ordered commands live in [`examples/basic/README.md`](examples/basic/README.md). Summary:

1. Start a local Consul dev agent: `consul agent -dev` (in-memory, local development only; ACLs off).
2. Start Vault with the lab config: `vault server -config=config/vault-consul-dev.hcl` (in-memory, local development only).
3. Initialise and unseal with placeholder values: `vault operator init -key-shares=1 -key-threshold=1`, then `vault operator unseal "<UNSEAL_KEY>"` and `export VAULT_TOKEN="<ROOT_TOKEN>"`.
4. Enable KV v2 at `secret/` with explicit TTLs: `vault secrets enable -path=secret -version=2 kv` then `vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/`.
5. Write a placeholder secret: `vault kv put secret/app/config username="<DB_USERNAME>" password="<DB_PASSWORD>"`.
6. Write the Vault policy and mint a short-lived application token: `vault policy write app-read-config policies/app-read-config.hcl` and `vault token create -policy=app-read-config -ttl=15m -display-name=app-config-reader`.
7. For a real cluster, produce the Consul ACL token first:
   ```bash
   consul acl policy create -name vault-storage -rules @config/consul-vault-policy.hcl
   consul acl token create -policy-name vault-storage -description "Vault storage backend"
   ```
   The token output contains a `SecretID` — export it as `CONSUL_HTTP_TOKEN` in the Vault server's environment (never commit it), and remove the `token` line from the config file.
8. Harden for production using `config/vault-consul.hcl`: TLS listener, `scheme = "https"` with `tls_ca_file` / `tls_cert_file` / `tls_key_file` / `tls_min_version`, `api_addr` and `cluster_addr` set per node.

## Verification

From the `integrations/consul/` directory (or the repository root with the script path adjusted):

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
vault status
# Expect: Sealed false, Storage Type consul, HA Mode standby or active

consul catalog services
# Expect: a line reading "vault" (registered automatically by the Consul storage backend)

consul kv get -keys vault/
# Expect: key names under vault/ (ciphertext records and metadata); values are never needed
```

`vault status` must report `Storage Type      consul`. `consul catalog services` lists `vault` once per Vault node. `consul kv get -keys vault/` prints key *names* only; never run `consul kv get` on those keys expecting readable data — the values are encrypted.

Run the read-only checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

It checks that Vault is initialised and unsealed, that the storage type is `consul`, that the KV mount and policies exist, and — when the `consul` CLI is available — that the `vault` service and the `vault/` key prefix exist in Consul. It prints `[OK]` / `[FAIL]` lines and never prints secret values.

## Rotation and revocation

Summary (full commands in [`rotate-revoke.md`](rotate-revoke.md)):

- **Consul ACL token:** create a second token with the same `vault-storage` policy, roll it out to Vault nodes (update `CONSUL_HTTP_TOKEN` or the `token` field, restart one node at a time), then `consul acl token delete -id <OLD_TOKEN_ACCESSOR>`.
- **TLS certificates:** replace the listener certificate/key and the Consul client certificate/key using your certificate management process, then restart Vault nodes one at a time; `vault status` confirms the new listener is serving.
- **Vault tokens and leases:** `vault token revoke -accessor <ACCESSOR>`, `vault lease revoke -prefix <path>`.
- **Teardown:** stop the Vault server and the local Consul dev agent; on a real cluster, disable the mount (`vault secrets disable secret/`), delete the policy (`vault policy delete app-read-config`) and delete the Consul token and policy (`consul acl token delete -id <ACCESSOR>`, `consul acl policy delete -name vault-storage`).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Vault logs `Permission denied` or `ACL not found` from Consul | Missing or wrong Consul ACL token, or the token's policy lacks `key_prefix "vault/"` / `session_prefix ""` | Export a valid token as `CONSUL_HTTP_TOKEN` on the Vault server, or update the `token` field; re-check the policy with `consul acl policy read -name vault-storage` |
| `dial tcp 127.0.0.1:8500: connect: connection refused` | Consul agent not running, or `address` points at the wrong host/port | Start Consul and confirm with `consul members`; set `address` to a reachable agent or server |
| `x509: certificate signed by unknown authority` | `scheme = "https"` without a trusted CA | Set `tls_ca_file` to the Consul CA certificate and `tls_cert_file` / `tls_key_file` if Consul requires client certificates |
| Vault starts but no `vault` service in `consul catalog services` | `disable_registration = true`, service name overridden with `service`, or the token lacks `service "vault"` write | Check the stanza, use `consul catalog services` and `consul acl token read -id <ACCESSOR>` |
| All nodes stay standby, or the active node changes repeatedly | Consul session expiry — network latency or clock skew between Vault and Consul | Raise `session_ttl` and `lock_wait_time` modestly, check Consul raft health and host clocks |
| `vault status` shows `Storage Type file` or `raft` | Vault started with the wrong config (or `-dev`) | Start `vault server -config=config/vault-consul.hcl`; `-dev` always uses in-memory storage |
| `Error initializing storage of type consul: failed to check for key` | Token policy too narrow, or Consul ACLs enabled but no token supplied | Verify `path = "vault/"` matches the policy and export `CONSUL_HTTP_TOKEN` |

## Security notes

- **Consul never sees plaintext.** Vault's barrier encrypts all values before they are written, so a Consul operator or a Consul snapshot reader sees only ciphertext. Consul metadata (key names, session names, service tags) is not encrypted.
- **The Consul ACL token is high value.** Whoever holds it can delete or roll back Vault's storage prefix and cause data loss or denial of service. Grant only the `vault-storage` policy, store the token in an environment variable or a secret manager, and rotate it as described in `rotate-revoke.md`.
- **Protect both hops with TLS in production.** Client-to-Vault uses the listener certificate; Vault-to-Consul uses `scheme = "https"` plus `tls_ca_file`, `tls_cert_file`, `tls_key_file` and `tls_min_version = "tls12"`. Keep `tls_skip_verify` at its default `false`.
- **Never store Vault unseal keys or root tokens in Consul.** They belong in your KMS or sealed escrow, not in the storage backend they protect.
- **Least privilege on the Vault side too.** `policies/app-read-config.hcl` grants only `read` on one KV v2 data path and its metadata. Application tokens are minted with `-ttl=15m` so a leaked token expires quickly.
- **Back up both layers.** A Vault snapshot and a Consul KV backup capture different things; test restore of both before you need them.

## Related

- [Vault core — policies, tokens and leases](../../vault-core/README.md)
- [KV v2 secrets engine](../../secrets/kv/README.md)
- [Operations: Raft HA (integrated storage alternative)](../../operations/raft-ha/README.md)
- [Operations: telemetry](../../operations/telemetry/README.md)
- [Operations: audit devices](../../operations/audit/README.md)
- [Operations: snapshot and restore](../../operations/snapshot-restore/README.md)
- [Integrations: monitoring (Prometheus and Grafana)](../monitoring/README.md)
- [Integrations: Vault Agent](../vault-agent/README.md)
- [Integrations: HCP Vault Dedicated](../hcp-vault/README.md)
- [Use case C1.12 — Raft snapshot and restore](../../use-cases/common/C1.12-raft-snapshot-and-restore.md)
- [Use case H1.1 — Raft HA production cluster](../../use-cases/heavy/H1.1-raft-ha-production-cluster.md)
