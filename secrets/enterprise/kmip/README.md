# KMIP — Vault Enterprise KMIP secrets engine

**Vault Enterprise** — requires a Vault Enterprise license with the **Advanced Data Protection (ADP)** module (KMIP included) or HCP Vault Dedicated. The KMIP secrets engine is not available in Vault Community Edition.

- **Edition:** Vault Enterprise with the ADP module licensed for KMIP. There is **no separate KMIP binary**: the Vault Enterprise server binary itself speaks KMIP to clients on a dedicated listener port; the "clients" are third-party KMIP client libraries and tools (storage arrays, databases, backup products, crypto libraries) that connect over mTLS.
- **Core API/CLI verified:** `vault secrets enable kmip`, `kmip/config`, `kmip/ca`, `kmip/listener/:name`, `kmip/scope/:scope`, `kmip/scope/:scope/role/:role`, `kmip/scope/:scope/role/:role/credential/{generate,sign,lookup,revoke}`, `kmip/scope/:scope/role/:role/credential` (Vault KMIP secrets engine API docs). Scopes are **singular**: `kmip/scope/<scope>` (not `kmip/scopes`).
- **What this folder contains:** two ACL policies in `policies/` (operator and a least-privilege credential broker), JSON payloads and scripts in `config/`, a client TLS template, a runnable walkthrough in `examples/basic/README.md`, a read-only [verify.sh](verify.sh), and [rotate-revoke.md](rotate-revoke.md).

## What it is

The KMIP secrets engine turns Vault Enterprise into a **Key Management Interoperability Protocol (KMIP) v1.4 server** so that external systems can manage cryptographic keys through their native KMIP client instead of a Vault-specific API. It speaks the OASIS KMIP protocol on its own TCP port (default `5696`), separate from the Vault HTTP API port, and authenticates clients with **mutual TLS client certificates** issued by Vault's KMIP CA. The scope and role are encoded inside the client certificate, so every KMIP request is authorized by which certificate the client presented.

Concepts:

| Object | Endpoint | What it is |
| --- | --- | --- |
| Engine mount | `vault secrets enable kmip` | The KMIP secrets engine at `kmip/`. |
| Listener config | `kmip/config` | Singleton config: `listen_addrs`, `server_hostnames`, `server_ips`, TLS CA and client-certificate defaults. First write generates the legacy KMIP CA. |
| Named CA (Vault 2.0+) | `kmip/ca/:name` | Additional CAs for signing client certificates or importing an external CA. |
| Named listener (Vault 2.0+) | `kmip/listener/:name` | Additional KMIP listener with its own CA, address, hostnames, and TLS settings. |
| Scope | `kmip/scope/:scope` | Isolation boundary: a separate namespace of KMIP keys, roles, and client certificates. |
| Role | `kmip/scope/:scope/role/:role` | Operation allow-list plus client-certificate settings (key type/bits, TTL, CA) for a class of clients. |
| Credential | `kmip/scope/:scope/role/:role/credential/generate` (also `/sign`, `/lookup`, `/revoke`, list) | Client certificate + private key returned **once at generation time**, or a Vault-signed CSR, or revocation by serial number. |

Verified `kmip/config` fields (no `tls_ca_file`/`tls_cert_file`/`tls_key_file` fields exist — Vault manages the CA and server certificate itself):

| Field | Default | Meaning |
| --- | --- | --- |
| `listen_addrs` | `["127.0.0.1:5696"]` | Addresses the KMIP listener binds. |
| `server_hostnames` | `["localhost"]` | DNS names placed in the KMIP server certificate (first is the CN). |
| `server_ips` | localhost IPs added automatically | IP SANs for the server certificate. |
| `tls_ca_key_type` | `ec` (`rsa` or `ec`) | Key type for the legacy KMIP CA. |
| `tls_ca_key_bits` | `521` | Key size for the legacy KMIP CA. |
| `tls_min_version` | `tls12` | Minimum TLS version on the KMIP listener. |
| `default_tls_client_key_type` | `ec` | Default key type for issued client certificates. |
| `default_tls_client_key_bits` | `521` | Default key size for issued client certificates. |
| `default_tls_client_ttl` | `86400` (24h) | Default lifetime of issued client certificates. |

Role fields include `ca` (named CA; legacy CA when omitted), `tls_client_key_type`, `tls_client_key_bits`, `tls_client_ttl`, and KMIP operation flags: `operation_all` or `operation_none` (mutually exclusive with the individual flags) plus `operation_activate`, `operation_add_attribute`, `operation_create`, `operation_decrypt`, `operation_destroy`, `operation_discover_versions`, `operation_encrypt`, `operation_get`, `operation_get_attribute_list`, `operation_get_attributes`, `operation_import`, `operation_locate`, `operation_query`, `operation_register`, `operation_rekey`, `operation_revoke` (and additional operation flags documented for the API such as `operation_sign`, `operation_mac`, `operation_rng_retrieve`).

**Managed keys and other Vault engines.** As documented at the time of this review, the KMIP secrets engine manages keys *inside* the KMIP scope for KMIP clients. There is no documented `managed_key` field that binds a KMIP scope's keys directly into Transit or PKI; Vault's own engines consume managed keys through the Key Management secrets engine / `sys/managed-keys` machinery (Vault Enterprise ADP). Confirm the exact integration available on your Vault version before designing around it.

## When to use it / When NOT to use it

Use KMIP when:

- You have an existing system (storage array, database TDE, backup appliance, HSM-aware application) that speaks **KMIP** and you want Vault Enterprise to be its key manager instead of a physical HSM or another KMS.
- You need **centralized key lifecycle** (create, activate, rotate/rekey, revoke, destroy) for many clients with per-client operation scopes and short-lived mTLS credentials.
- You need **isolation between tenants or applications** — separate scopes keep keys and roles apart.
- You want client onboarding automated: a Vault-token holder generates or signs client certificates for a specific role (see `policies/kmip-key-service.hcl`).

Do NOT use KMIP when:

- You are not licensed for Vault Enterprise ADP/KMIP or HCP Vault Dedicated.
- The consuming system can call Vault's HTTP API directly — [Transit](../../../secrets/transit/README.md) is simpler for encryption-as-a-service and [PKI](../../../secrets/pki/README.md) for certificates.
- You need **format-preserving encryption, masking, or tokenization** — that is [Transform](../transform/README.md).
- You expect to manage Vault-stored secrets (KV) through KMIP — KMIP manages cryptographic objects for KMIP clients, not KV secrets.
- You need a hardware root of trust — KMIP in Vault is software-based unless combined with [seal wrap](../../../operations/enterprise/seal-wrap/README.md) / HSM auto-unseal.

## How it works

```text
   Vault Enterprise cluster (ADP/KMIP licensed)                    External KMIP client
  +--------------------------------------------+                +-------------------------+
  |  Vault API listener (8200)                 |                | KMIP client library /   |
  |    vault login / token auth                |                | appliance               |
  |        |                                   |                |  - KMIP 1.4 over TLS    |
  |        v                                   |                |  - client cert + key    |
  |  kmip/ secrets engine                      |                |  - server CA chain      |
  |    kmip/config --> listener 0.0.0.0:5696   |<--- mTLS ------+          |              |
  |      (legacy KMIP CA generated on first    |   TCP 5696     +----------+--------------+
  |       write; server cert for hostnames)    |                            |
  |        |                                   |                            |
  |        v                                   |                            |
  |  scope "payments"                          |                            |
  |    role "app"  (operation_create, get, ...)|<--- client cert embeds ----+
  |      credential/generate --> cert+key (once)      scope + role
  |      credential/sign     --> cert only (CSR)
  |      credential/revoke   --> by serial number
  |    role "admin" (operation_all)            |
  |                                            |
  |  KMIP objects stored inside the scope:     |
  |    symmetric keys, key pairs, rotation     |
  +--------------------------------------------+

   Operator path (Vault token, port 8200):  vault write kmip/scope/payments/role/app/credential/generate
                                            (0600 file; private key shown ONLY here, once)
```

Typical onboarding flow:

1. An operator enables `kmip` and writes `kmip/config` with the listen address, hostnames, and TLS defaults. Vault generates the legacy KMIP CA.
2. The operator creates a scope (`vault write -f kmip/scope/<scope>`) and one or more roles with only the KMIP operations each client class needs.
3. A credential broker (Vault token with `kmip-key-service`-style policy) calls `.../credential/generate` to obtain a client certificate and private key for a role, or the client generates its own key and sends a CSR to `.../credential/sign`.
4. The client configures its KMIP client with the certificate, key, and CA chain (see `config/kmip-client-tls.conf`), connects to the KMIP listener on port 5696 over mTLS, and issues KMIP operations within its role's allow-list.
5. Keys can be rotated/revoked through standard KMIP operations (Rekey, Revoke, Destroy) that the role must allow; client certificates are rotated by generating new ones and revoking the old serial numbers.

Operational facts from the Vault Enterprise KMIP documentation:

- Vault acts as a **KMIP v1.4 server**; conformance profiles listed by HashiCorp include Baseline Server, Symmetric Key Lifecycle Server, Basic Cryptographic Server, Asymmetric Key Lifecycle Server, and Advanced Cryptographic Server.
- **Every cluster node** uses the same KMIP listener configuration; clients may connect to the active node or a performance standby, so an L4 TCP load balancer in front of port 5696 is supported.
- The **legacy KMIP CA** is created automatically on first `kmip/config` write; it cannot be imported. Vault 2.0+ adds **named CAs** and **named listeners** for finer control.
- **Client certificate private keys are returned only at generation time.** `credential/lookup` never returns a private key; `credential/sign` never sees it.
- Revoking a client certificate (by serial number or certificate) blocks new TLS connections using it; Vault does not issue Vault leases for KMIP — the client certificate itself is the renewable credential.
- An **experimental Alpha Client API** exists behind the `-experiment kmip.client_api.alpha1` flag (XML templates); it is not covered by this walkthrough.

## Prerequisites

- A **Vault Enterprise** cluster (or HCP Vault Dedicated) licensed for the **ADP/KMIP** module. Step 1 of the walkthrough fails fast if `vault secrets enable kmip` is rejected.
- A KMIP listener address reachable by clients: the port in `listen_addrs` (default `5696`) must not collide with the Vault API listener and must pass through any firewall or L4 load balancer.
- A DNS name and/or IP that clients will use to reach the KMIP listener (`<KMIP_SERVER_HOSTNAME>`, `<VAULT_NODE_IP>`), matching `server_hostnames`/`server_ips` so the server certificate validates.
- Vault CLI on `PATH` with `VAULT_ADDR`, `VAULT_CACERT` (if needed), `VAULT_TOKEN` set; a credential broker token policy from [`policies/kmip-key-service.hcl`](policies/kmip-key-service.hcl) and an operator policy from [`policies/kmip-admin.hcl`](policies/kmip-admin.hcl).
- `jq` for extracting the serial number / PEM fields without printing them.
- A KMIP client that supports KMIP 1.4 over TLS with client certificates (any third-party KMIP client, or `openssl s_client -connect <KMIP_SERVER_HOST>:5696 -cert ... -key ...` for a TLS handshake smoke test). No KMIP-specific binary is shipped with Vault.
- **Never print, commit, or paste the generated private key.** It is returned once and must be treated like any other private key.

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). In summary:

1. Confirm Vault Enterprise and enable the engine at `kmip/` with explicit TTLs (`-default-lease-ttl=1h -max-lease-ttl=24h`, then `vault secrets tune`).
2. Write the ACL policies and configure `kmip/config` (`listen_addrs`, `server_hostnames`, `server_ips`, TLS defaults). This generates the legacy KMIP CA and starts the KMIP listener.
3. Create the `payments` scope (`vault write -f kmip/scope/payments`) and two roles: `app` (11 specific operations, `tls_client_ttl=24h`) and `admin` (`operation_all=true`).
4. Generate a client credential for `payments/app` into a `0600` JSON file with `umask 077`, print only the serial number, split the certificate, key, and CA chain into placeholder-named PEM files on the same host, then delete the JSON file — never echo the private key.
5. Alternative: generate a key pair with `openssl`, create a CSR, and have Vault sign it with `credential/sign` (certificate only; the key never leaves the client).
6. Point a KMIP 1.4 client at the listener using the settings in `config/kmip-client-tls.conf`; verify the TLS handshake with `openssl s_client` and (if available) issue a KMIP operation with your client.
7. Operator inspection: `vault list kmip/scope`, `vault read kmip/scope/payments/role/app`, `vault list kmip/scope/payments/role/app/credential`, and `vault read kmip/scope/payments/role/app/credential/lookup serial_number="$KMIP_CLIENT_SERIAL"` (returns certificate metadata only).
8. Revoke the client certificate by serial number and confirm the list no longer shows it as active.
9. Run `bash ../../verify.sh` from `examples/basic/` for read-only verification.

## Verification

From `secrets/enterprise/kmip/examples/basic`, run [`../../verify.sh`](verify.sh) (or `bash verify.sh` from the topic folder). It is read-only and never prints private keys, certificates, or credential JSON:

- prints `vault status` fields and checks the binary reports `+ent`;
- checks the `kmip/` mount exists, is type `kmip`, and has the expected default/max lease TTLs via `vault read sys/mounts/kmip/tune`;
- reads `sys/mounts/kmip`-level metadata only; it does **not** call `credential/generate` (that would mint a new private key);
- reads the non-secret fields of `kmip/config` (`listen_addrs`, `server_hostnames`, `tls_min_version`, `default_tls_client_ttl`) and reports `[OK]`/`[FAIL]` without printing keys;
- lists `kmip/scope`, checks `payments` is present, lists `kmip/scope/payments/role`, checks `app` and `admin`, and reads each role's operation flags and `tls_client_ttl`;
- lists `kmip/scope/payments/role/app/credential` names (serial numbers only);
- uses `vault token capabilities` to report whether the current token can administer the scope or only manage credentials.

Manual checks: `vault list kmip/ca` (named CAs on Vault 2.0+), `vault read kmip/config`, and a TLS handshake probe against port 5696 with the issued client certificate.

## Rotation and revocation

Full procedures are in [rotate-revoke.md](rotate-revoke.md). Highlights:

- **Client certificates:** credentials are time-limited (`tls_client_ttl=24h`; engine default `default_tls_client_ttl=86400`). Rotate by generating a new credential for the same role into a `0600` file, installing it on the client, then revoking the old serial number: `vault write kmip/scope/payments/role/app/credential/revoke serial_number="<OLD_SERIAL>"`. Prefer `credential/sign` with a client-generated CSR so private keys never transit Vault.
- **Key rotation inside a scope:** KMIP managed keys are rotated with KMIP operations (Rekey / Revoke / Destroy) that the role must permit (`operation_rekey`, `operation_revoke`, `operation_destroy`); only the `admin` role in this example allows them. These are protocol operations from a KMIP client, not Vault CLI writes.
- **CA rotation:** the legacy KMIP CA is generated and managed by Vault (not importable). Vault 2.0+ named CAs (`kmip/ca/<name>`) and named listeners (`kmip/listener/<name>`) can be replaced by creating new ones with fresh keys and deleting the old after clients migrate.
- **Tokens and leases:** KMIP issues no Vault leases. Revoke operator and broker tokens by accessor (`vault token revoke -mode=accessor <ACCESSOR>`).
- **Deletion order:** roles first, then scopes (with `force=true` when managed objects exist: `vault delete kmip/scope/payments force=true`), then named listeners/CAs, then ACL policies, and finally `vault secrets disable kmip/` — which stops the listener and destroys the CA, scopes, keys, and client certificates. Shred local credential files afterwards.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault secrets enable kmip` fails with a license error | Cluster is not Vault Enterprise or not licensed for ADP/KMIP | Check `vault version` for `+ent` and `sys/license/status`; run on a licensed cluster or HCP Vault Dedicated. |
| `vault read kmip/config` returns "could not find" / config not found | `kmip/config` was never written (no listener configured yet) | Write `kmip/config` (Step 2); the first write generates the legacy CA and opens the listener. |
| KMIP client TLS handshake fails with `no suitable key share` or protocol error | Client and server have no common TLS version/cipher | Keep `tls_min_version=tls12` on `kmip/config` and configure the client for TLS 1.2 or later. |
| Client cert rejected by the listener (unknown CA) | Client was issued under a different CA than the listener's, or the CA chain was not presented | Use the certificate, key, and CA chain from the same `credential/generate` response (or named CA on Vault 2.0+ listeners). Present the full `ca_chain`. |
| Certificate validation error mentioning the server name | `server_hostnames`/`server_ips` in `kmip/config` do not include the hostname/IP the client dials | Add the client-facing DNS name and IP to `server_hostnames`/`server_ips` and re-write `kmip/config`. |
| `403` / KMIP `PermissionDenied` on an operation | The role's `operation_*` flags do not include the requested operation, or `operation_none` is set | Read `kmip/scope/<scope>/role/<role>` and enable only the needed `operation_*` flags (rewrite the role). |
| `credential/lookup` does not return the private key | By design: the private key is only returned at `credential/generate` time | Generate a new credential and revoke the old serial number; there is no way to recover the old key. |
| Client suddenly cannot connect after it worked earlier | Client certificate passed its TTL (24h for these roles) or was revoked | Generate a new credential for the role, install it, and check `credential/lookup` for the old serial number's revocation status. |
| `credential/sign` rejects a CSR | CSR key type/bits do not match the role (`tls_client_key_type`/`tls_client_key_bits`, defaults EC P-521) | Generate the client key with the same algorithm and curve/size as the role, or adjust the role. |
| `vault delete kmip/scope/<scope>` fails | KMIP managed objects exist in the scope; the `force` parameter is required | Use `vault delete kmip/scope/<scope> force=true` — this destroys all objects in the scope. |
| Client connects but there is no "KMIP binary" to run | Vault ships no standalone KMIP daemon: the Vault Enterprise server process serves KMIP, and clients are third-party KMIP tools/libraries | Use a KMIP 1.4 client against `<KMIP_SERVER_HOST>:5696`, or test the TLS layer with `openssl s_client`; do not look for a Vault-side KMIP binary. |

## Security notes

- **The private key is shown once.** `credential/generate` returns the client private key in the response; write it directly to a `0600` file with `umask 077`, never print it, never pass it as a command-line argument, and delete any intermediate JSON file after splitting it. Prefer `credential/sign` so the private key never leaves the client host.
- **Least-privilege roles.** Give each client class a role with only the KMIP operations it needs (the `app` role here has 11 flags, not `operation_all`). Keep `operation_all` for a break-glass `admin` role with a short `tls_client_ttl`. A leaked client certificate can only do what its role allows until it expires or is revoked.
- **Short certificate lifetimes.** `tls_client_ttl=24h` (and engine default `default_tls_client_ttl=86400`) bounds the damage from a stolen credential; automate renewal through your credential broker (`policies/kmip-key-service.hcl` is scoped to one role's credential endpoints only).
- **Do not reuse the Vault token as a KMIP credential.** Clients authenticate to KMIP with mTLS certificates, not Vault tokens. Broker tokens should be short-TTL and limited to `kmip/scope/<scope>/role/<role>/credential/*`.
- **Scope isolation.** Scopes separate keys and roles; use one scope per application or tenant, and name roles meaningfully since the scope and role are embedded in each client certificate.
- **Network exposure.** The KMIP listener is a separate port reachable by external systems. Restrict it with firewalls/mTLS-only access, expose it only on internal interfaces where possible (`listen_addrs`), and remember every cluster node serves the same KMIP listener config — standbys accept connections too, so an L4 load balancer works but multiplies the exposed surface.
- **CA custody.** The legacy KMIP CA is generated and kept by Vault. On Vault 2.0+ use named CAs if you need external CA material or multiple trust domains; never export CA private keys.
- **Revocation is not deletion.** Revoking a client certificate blocks its TLS connections; it does not delete KMIP keys created under that role. Rotate/revoke keys through KMIP operations or destroy the scope deliberately.
- **Audit.** Enable audit devices; Vault audit logs include requests to `kmip/*` management endpoints. KMIP protocol operations happen on the KMIP listener, so record KMIP-level activity on the client side as well.
- **Seal wrap / auto-unseal.** KMIP key material is encrypted by Vault's barrier like any other secrets engine data; combine with [seal wrap](../../../operations/enterprise/seal-wrap/README.md) or HSM auto-unseal if you need hardware-backed key protection.

## Related

- [Example walkthrough](examples/basic/README.md)
- [Verification script](verify.sh)
- [Rotation and revocation](rotate-revoke.md)
- [Transform secrets engine](../transform/README.md) — the other Vault Enterprise ADP secrets engine (FPE, masking, tokenization).
- [Transit secrets engine](../../../secrets/transit/README.md) — encryption-as-a-service over the Vault HTTP API.
- [PKI secrets engine](../../../secrets/pki/README.md) — X.509 certificates issued by Vault for TLS (KMIP client certificates are separate and issued by the KMIP CA).
- [KV secrets engine](../../../secrets/kv/README.md) — secrets storage for applications.
- [Vault core basics](../../../vault-core/README.md) — tokens, policies, and leases.
- [Token auth methods](../../../auth/token/README.md) — minting short-lived operator and broker tokens.
- [Seal wrap](../../../operations/enterprise/seal-wrap/README.md) — additional Enterprise data protection for key material.
- [Sentinel](../../../operations/enterprise/sentinel/README.md) — policy-as-code guardrails on KMIP management paths.
- [Audit devices](../../../operations/audit/README.md) — recording KMIP management requests.
- [Vault Agent](../../../integrations/vault-agent/README.md) — delivering short-lived tokens to credential brokers.
- [Use cases](../../../use-cases/README.md) — where KMIP fits in larger designs.
