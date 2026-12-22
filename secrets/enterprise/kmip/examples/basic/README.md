# KMIP — basic walkthrough (Vault Enterprise)

> **Scope and safety:** this walkthrough runs against a Vault Enterprise cluster you own (dev or lab) licensed for ADP/KMIP. It enables the `kmip` engine, writes the listener config, creates one scope and two roles, and generates one short-lived client credential into a `0600` file. **The generated private key is returned only once and must never be printed, pasted, or committed.** Every hostname, IP, and path below is a placeholder (`<KMIP_SERVER_HOSTNAME>`, `<VAULT_NODE_IP>`, `<CLIENT_KEY_PATH>`, …). Run the commands from `secrets/enterprise/kmip/examples/basic/`; paths are relative to `secrets/enterprise/kmip/`.

**Prerequisite:** a **Vault Enterprise** licensed cluster (or HCP Vault Dedicated) with the **ADP/KMIP** module, plus a KMIP listener port (default `5696`) reachable by your KMIP client. There is no separate KMIP binary: the Vault Enterprise server process serves KMIP on its own port, and your KMIP client is a third-party KMIP 1.4 library or tool. Also install `jq` and `openssl` for the credential-splitting and TLS smoke-test steps.

## Prerequisites

- Vault Enterprise cluster licensed for ADP/KMIP, reachable at `<VAULT_ADDR>` on its normal API port.
- The Vault CLI on `PATH` with `VAULT_ADDR`, `VAULT_CACERT` (if needed), `VAULT_TOKEN` (root or operator for setup).
- A client-facing DNS name for the KMIP listener (`<KMIP_SERVER_HOSTNAME>`) and the node IP or LB IP clients will dial (`<VAULT_NODE_IP>`); these go into the KMIP server certificate SANs.
- `jq` (reads the credential JSON without printing it) and `openssl` (CSR generation and TLS handshake check).
- ACL policy files: [`../../policies/kmip-admin.hcl`](../../policies/kmip-admin.hcl) and [`../../policies/kmip-key-service.hcl`](../../policies/kmip-key-service.hcl).
- Setup/config templates: [`../../config/kmip-config.json`](../../config/kmip-config.json), [`../../config/kmip-named-listener.json`](../../config/kmip-named-listener.json) (Vault 2.0+), [`../../config/kmip-setup.sh`](../../config/kmip-setup.sh), [`../../config/kmip-credential-generate.sh`](../../config/kmip-credential-generate.sh), [`../../config/kmip-client-tls.conf`](../../config/kmip-client-tls.conf).

## Step 1 — Set the operator context and confirm Enterprise

```bash
export VAULT_ADDR="<VAULT_ADDR>"
# export VAULT_CACERT="<CA_CERT_PATH>"   # only if the cluster uses a private CA
export VAULT_TOKEN="<ROOT_TOKEN>"

vault version
# expect the output to end in "+ent"

export KMIP_SERVER_HOSTNAME="<KMIP_SERVER_HOSTNAME>"
export VAULT_NODE_IP="<VAULT_NODE_IP>"
```

## Step 2 — Write the ACL policies

```bash
vault policy write kmip-admin ../../policies/kmip-admin.hcl
vault policy write kmip-key-service ../../policies/kmip-key-service.hcl

vault policy list
```

`kmip-key-service` is the credential-broker policy: it can only generate, sign, look up, revoke, and list credentials for `kmip/scope/payments/role/app`. It cannot read `kmip/config` or touch any other scope.

## Step 3 — Enable the KMIP engine at `kmip/` with explicit TTLs

```bash
vault secrets enable -path=kmip -default-lease-ttl=1h -max-lease-ttl=24h kmip
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h kmip/
```

KMIP issues no Vault leases of its own, but the mount is tuned explicitly for consistency with every engine in this library. If `vault secrets enable` returns a license error, stop: this cluster is not licensed for ADP/KMIP.

## Step 4 — Configure the KMIP listener (`kmip/config`)

```bash
vault write kmip/config \
  listen_addrs="0.0.0.0:5696" \
  server_hostnames="$KMIP_SERVER_HOSTNAME" \
  server_ips="$VAULT_NODE_IP" \
  tls_ca_key_type=ec \
  tls_ca_key_bits=521 \
  tls_min_version=tls12 \
  default_tls_client_key_type=ec \
  default_tls_client_key_bits=521 \
  default_tls_client_ttl=24h

vault read kmip/config | grep -E 'listen_addrs|server_hostnames|server_ips|tls_min_version|default_tls_client_ttl'
```

The first write generates the **legacy KMIP CA** and starts the listener on the configured address. The JSON form of the same payload is [`../../config/kmip-config.json`](../../config/kmip-config.json) (`vault write kmip/config @../../config/kmip-config.json` after replacing the placeholders). Vault 2.0+ also supports named CAs (`kmip/ca/<name>`) and named listeners (`kmip/listener/<name>`, payload in [`../../config/kmip-named-listener.json`](../../config/kmip-named-listener.json)).

The CA certificate is public material. If you want to inspect it: `vault read kmip/ca`.

## Step 5 — Create the scope and roles

```bash
# Scope: isolation boundary for keys, roles, and client certificates.
vault write -f kmip/scope/payments

# Application role: only the operations a payment service needs, 24h client certs.
vault write kmip/scope/payments/role/app \
  tls_client_ttl=24h \
  operation_create=true \
  operation_get=true \
  operation_get_attributes=true \
  operation_get_attribute_list=true \
  operation_locate=true \
  operation_encrypt=true \
  operation_decrypt=true \
  operation_activate=true \
  operation_discover_versions=true \
  operation_query=true

# Break-glass admin role: every operation, still only 24h client certs.
vault write kmip/scope/payments/role/admin \
  operation_all=true \
  tls_client_ttl=24h

vault list kmip/scope
vault list kmip/scope/payments/role
vault read kmip/scope/payments/role/app | grep -E 'operation_|tls_client_ttl'
```

Steps 3–5 are wrapped in [`../../config/kmip-setup.sh`](../../config/kmip-setup.sh) (`KMIP_SERVER_HOSTNAME` and `VAULT_NODE_IP` must be exported first).

## Step 6 — Generate a client credential without ever printing it

```bash
export KMIP_CLIENT_JSON="./kmip-app-credential.json"

# Create the response file owner-only before Vault writes the private key into it.
( umask 077; vault write -format=json \
    kmip/scope/payments/role/app/credential/generate \
    > "$KMIP_CLIENT_JSON" )
chmod 600 "$KMIP_CLIENT_JSON"

# Extract only the serial number for later lookup/revocation.
export KMIP_CLIENT_SERIAL="$(jq -r '.data.serial_number' "$KMIP_CLIENT_JSON")"
echo "issued credential serial: $KMIP_CLIENT_SERIAL"
```

Split the certificate, private key, and CA chain into separate files on the machine that runs the KMIP client (the redirect targets are placeholders — replace them with real paths):

```bash
jq -r '.data.private_key' "$KMIP_CLIENT_JSON" > "<CLIENT_KEY_PATH>"
jq -r '.data.certificate' "$KMIP_CLIENT_JSON" > "<CLIENT_CERT_PATH>"
jq -r '.data.ca_chain[]'   "$KMIP_CLIENT_JSON" > "<CLIENT_CA_CHAIN_PATH>"
chmod 600 "<CLIENT_KEY_PATH>" "<CLIENT_CERT_PATH>" "<CLIENT_CA_CHAIN_PATH>"

# Remove the combined JSON; the private key now exists only in <CLIENT_KEY_PATH>.
rm -f "$KMIP_CLIENT_JSON"
```

`vault write ... credential/generate` also accepts `format=pem_bundle` (default), `pem`, or `der`. The same flow is scripted in [`../../config/kmip-credential-generate.sh`](../../config/kmip-credential-generate.sh), which prints only the serial number and output path.

**Never** `cat`, `echo`, or paste the contents of the credential JSON or `<CLIENT_KEY_PATH>`. The private key cannot be retrieved again from Vault.

## Step 7 — Alternative: client-generated key signed by Vault (CSR)

Use this path when the private key must never leave the client host. The CSR's key type and size must match the role's client key settings — the default here is EC with curve P-521 (`default_tls_client_key_bits=521`).

```bash
# On the client host:
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-521 -out "<CLIENT_KEY_PATH>"
chmod 600 "<CLIENT_KEY_PATH>"
openssl req -new -key "<CLIENT_KEY_PATH>" -out "<CSR_PATH>" -subj "/CN=payments-app"

# Sign the CSR through the broker path; only the certificate comes back.
vault write -format=json \
  kmip/scope/payments/role/app/credential/sign \
  csr="$(cat "<CSR_PATH>")" \
  | jq -r '.data.certificate' > "<CLIENT_CERT_PATH>"
chmod 600 "<CLIENT_CERT_PATH>"

# Public CA chain: read kmip/ca and save the PEM certificate(s) into <CLIENT_CA_CHAIN_PATH>.
vault read kmip/ca
```

`credential/sign` returns the CA chain and signed certificate, never the private key.

## Step 8 — Point a KMIP client at the listener

Configure a third-party KMIP 1.4 client with the settings in [`../../config/kmip-client-tls.conf`](../../config/kmip-client-tls.conf): host `<KMIP_SERVER_HOST>`, port `5696`, TLS 1.2 or later, `ca_cert=<CLIENT_CA_CHAIN_PATH>`, `client_cert=<CLIENT_CERT_PATH>`, `client_key=<CLIENT_KEY_PATH>`.

As a TLS-only smoke test (no KMIP payload, just the mTLS handshake and CA validation):

```bash
openssl s_client \
  -connect "<KMIP_SERVER_HOST>:5696" \
  -cert "<CLIENT_CERT_PATH>" \
  -key "<CLIENT_KEY_PATH>" \
  -CAfile "<CLIENT_CA_CHAIN_PATH>" \
  -tls1_2 -brief </dev/null
```

A successful handshake proves the listener, server certificate SANs, CA chain, and client certificate all line up. Actual KMIP operations (Create, Get, Activate, Encrypt, Decrypt, Locate, Rekey, Revoke, Destroy) come from your KMIP client and are limited to the operations enabled on the `app` role. Keys created by the client are stored **inside the `payments` scope**; the scope and role are embedded in the client certificate.

**Note on "managed keys" consumed by other Vault engines:** as documented at the time of this review, KMIP keys live inside KMIP scopes for KMIP clients; the documentation does not describe a field that binds a KMIP scope's keys directly into Transit or PKI. Vault's own engines consume managed keys through the Key Management secrets engine / `sys/managed-keys` (Vault Enterprise ADP). Confirm what your Vault version supports before designing cross-engine key use; this walkthrough does not assume any such binding.

## Step 9 — Operator inspection (no secrets printed)

```bash
vault list kmip/scope
vault read kmip/scope/payments/role/app | grep -E 'operation_|tls_client_ttl'
vault list kmip/scope/payments/role/app/credential

# Certificate metadata only: lookup never returns a private key.
vault read -format=json kmip/scope/payments/role/app/credential/lookup \
  serial_number="$KMIP_CLIENT_SERIAL" \
  | jq '{serial_number: .data.serial_number, revocation_time: (.data.revocation_time // "not revoked")}'
```

## Step 10 — Revoke the client certificate

```bash
vault write kmip/scope/payments/role/app/credential/revoke \
  serial_number="$KMIP_CLIENT_SERIAL"

vault read -format=json kmip/scope/payments/role/app/credential/lookup \
  serial_number="$KMIP_CLIENT_SERIAL" \
  | jq '{serial_number: .data.serial_number, revocation_time: .data.revocation_time}'
```

After revocation the client can no longer open new TLS connections with that certificate. Keys inside the scope are unaffected; rotate or destroy those through KMIP operations.

## Step 11 — Least-privilege broker check

```bash
BROKER_TOKEN="$(vault token create -policy=kmip-key-service -ttl=1h -renewable=false -field=token)"

VAULT_TOKEN="$BROKER_TOKEN" vault token capabilities kmip/scope/payments/role/app/credential/generate  # update
VAULT_TOKEN="$BROKER_TOKEN" vault token capabilities kmip/scope/payments/role/app/credential/revoke    # update
VAULT_TOKEN="$BROKER_TOKEN" vault token capabilities kmip/scope/other/role/app/credential/generate    # deny
VAULT_TOKEN="$BROKER_TOKEN" vault token capabilities kmip/scope/payments/role/admin/credential/generate # deny

VAULT_TOKEN="$BROKER_TOKEN" vault list kmip/scope/payments/role/app/credential
VAULT_TOKEN="$BROKER_TOKEN" vault read kmip/config \
  || echo "denied as expected: broker cannot read the KMIP listener config"
```

## Step 12 — Verification

```bash
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only: it inspects the mount, `kmip/config` non-secret fields, scopes, roles, credential serial list, and token capabilities. It never calls `credential/generate`, `credential/sign`, or `credential/lookup`, and never prints key or certificate material.

## Step 13 — Teardown

Full rotation, revocation, and verification-of-removal procedures are in [`../../rotate-revoke.md`](../../rotate-revoke.md). The short version:

```bash
vault token revoke "$BROKER_TOKEN"

vault delete kmip/scope/payments/role/app
vault delete kmip/scope/payments/role/admin

# force=true is required when KMIP managed objects exist in the scope;
# it destroys every key and certificate in the scope.
vault delete kmip/scope/payments force=true

vault policy delete kmip-key-service
vault policy delete kmip-admin

# Stops the KMIP listener and destroys the CA, scopes, keys, and client certs.
vault secrets disable kmip/

# Remove local credential artefacts from the host that held them.
rm -f "<CLIENT_KEY_PATH>" "<CLIENT_CERT_PATH>" "<CLIENT_CA_CHAIN_PATH>" "<CSR_PATH>"
```

## What just happened

- **Vault Enterprise became a KMIP 1.4 server on port 5696.** `kmip/config` set the listen address, server certificate SANs, and TLS/client-certificate defaults; the first write generated the legacy KMIP CA that signs both the server certificate and every client certificate.
- **Scope → role → credential is the authorization chain.** The `payments` scope isolated the keys; the `app` role allowed only 11 KMIP operations and issued 24h client certificates; the `admin` role allowed everything for break-glass. The client certificate embeds the scope and role, so the KMIP listener authorizes each request from the certificate alone — no Vault token is involved on the KMIP port.
- **The private key appeared exactly once.** `credential/generate` returned `certificate`, `private_key`, `ca_chain`, and `serial_number`; the response went straight into a `0600` file under `umask 077`, only the serial number was echoed, and the JSON was deleted after splitting. The CSR path (`credential/sign`) avoided moving a private key at all, and `credential/lookup` confirmed no key is retrievable later.
- **Client certificates are the renewable credential.** `tls_client_ttl=24h` bounded their lifetime; revocation was a serial-number write, after which new TLS handshakes fail. KMIP creates no Vault leases.
- **Least privilege at the Vault layer too.** The broker token could generate/revoke credentials for `payments/app` only; it was denied on another scope, on the `admin` role, and on `kmip/config`.
- **No cross-engine managed_key binding was assumed.** KMIP keys stay in the scope for KMIP clients; Vault-native engines use the Key Management / `sys/managed-keys` path.

## Version notes to confirm

- **ADP/KMIP licensing:** Vault Enterprise 1.11+ is the earliest line with the standalone `kmip` secrets engine; named CAs (`kmip/ca/<name>`) and named listeners (`kmip/listener/<name>`) require Vault 2.0+. On older 1.x versions only the legacy CA and `kmip/config` listener exist.
- **`kmip/config` fields:** the field list used here (`listen_addrs`, `server_hostnames`, `server_ips`, `tls_ca_key_type`, `tls_ca_key_bits`, `tls_min_version`, `default_tls_client_key_type`, `default_tls_client_key_bits`, `default_tls_client_ttl`) comes from the API reference at time of writing. There are no `tls_ca_file`/`tls_cert_file`/`tls_key_file` fields. Confirm field names on your version with `vault read kmip/config`.
- **Role operation flags:** the documented role API lists the `operation_*` flags used in Step 5 plus additional ones (for example `operation_sign`, `operation_mac_verify`, `operation_rekey_keypair`, `operation_rng_retrieve`) depending on KMIP profile support in your build. `operation_all` and `operation_none` are mutually exclusive with the individual flags.
- **`vault read kmip/ca`** returns the public CA certificate PEM; the exact JSON key names are version-dependent, which is why Step 7 saves the printed PEM rather than a guessed field name.
- **KMIP client API (Alpha):** enabled with `-experiment kmip.client_api.alpha1`; not used here.
- **Managed keys:** confirm on your version whether any documented binding exists between KMIP scopes and other engines' managed-key settings; none was documented at time of review.
