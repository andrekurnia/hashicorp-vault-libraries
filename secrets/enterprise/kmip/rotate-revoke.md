# KMIP — rotation and revocation (Vault Enterprise)

This page covers rotating KMIP client certificates, rotating keys and CAs inside a Vault Enterprise KMIP deployment, revoking credentials, deleting scopes/roles/listeners, disabling the mount, and verifying removal. Run it from `secrets/enterprise/kmip/` with `VAULT_ADDR` and an operator `VAULT_TOKEN` exported. Nothing here prints a private key, certificate, or credential JSON: generation writes straight into a `0600` file under `umask 077`, and only serial numbers are printed.

## 1. Rotate a KMIP client certificate

Client certificates issued for the example roles live 24h (`tls_client_ttl=24h`). Rotate before expiry by generating a new credential for the same role, installing it on the client, then revoking the old serial number.

```bash
# 1. Generate the replacement for payments/app into an owner-only file.
( umask 077; vault write -format=json \
    kmip/scope/payments/role/app/credential/generate \
    > ./kmip-app-credential-new.json )
chmod 600 ./kmip-app-credential-new.json

NEW_SERIAL="$(jq -r '.data.serial_number' ./kmip-app-credential-new.json)"
echo "new credential serial: ${NEW_SERIAL}"
```

Split the new credential into the client's certificate, key, and CA chain files (replace the placeholders with the real paths used on the client host), then remove the combined JSON:

```bash
jq -r '.data.private_key' ./kmip-app-credential-new.json > "<CLIENT_KEY_PATH>"
jq -r '.data.certificate' ./kmip-app-credential-new.json > "<CLIENT_CERT_PATH>"
jq -r '.data.ca_chain[]'   ./kmip-app-credential-new.json > "<CLIENT_CA_CHAIN_PATH>"
chmod 600 "<CLIENT_KEY_PATH>" "<CLIENT_CERT_PATH>" "<CLIENT_CA_CHAIN_PATH>"
rm -f ./kmip-app-credential-new.json
```

Install the new files on the client (reload or restart the KMIP client), confirm it connects, then revoke the previous serial number:

```bash
# OLD_SERIAL was recorded from the previous credential generation step.
vault write kmip/scope/payments/role/app/credential/revoke serial_number="<OLD_SERIAL>"
```

**Preferred alternative — CSR rotation** so the private key never leaves the client:

```bash
# On the client host, with key type/size matching the role (default EC P-521):
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-521 -out "<CLIENT_KEY_PATH>"
chmod 600 "<CLIENT_KEY_PATH>"
openssl req -new -key "<CLIENT_KEY_PATH>" -out "<CSR_PATH>" -subj "/CN=payments-app"

# Sign through Vault; only the certificate is returned.
vault write -format=json \
  kmip/scope/payments/role/app/credential/sign \
  csr="$(cat "<CSR_PATH>")" \
  | jq -r '.data.certificate' > "<CLIENT_CERT_PATH>"
chmod 600 "<CLIENT_CERT_PATH>"
rm -f "<CSR_PATH>"
```

For a fleet of clients, let a broker token holding `kmip-key-service` perform the generate/sign/revoke calls; it is limited to the `payments/app` credential endpoints.

## 2. Revoke a client certificate

Revocation takes either a serial number or a PEM certificate, exactly one of the two. Revocation blocks new TLS connections that present the certificate.

```bash
# Inspect first: certificate metadata only, no private key is ever returned.
vault read -format=json kmip/scope/payments/role/app/credential/lookup \
  serial_number="<SERIAL_NUMBER>" \
  | jq '{serial_number: .data.serial_number, revocation_time: .data.revocation_time}'

# Revoke by serial number.
vault write kmip/scope/payments/role/app/credential/revoke serial_number="<SERIAL_NUMBER>"

# Or revoke by certificate PEM.
vault write kmip/scope/payments/role/app/credential/revoke certificate=@"<CLIENT_CERT_PATH>"

# List the serial numbers still issued for the role.
vault list kmip/scope/payments/role/app/credential

# Confirm the revocation time is set.
vault read -format=json kmip/scope/payments/role/app/credential/lookup \
  serial_number="<SERIAL_NUMBER>" \
  | jq '{serial_number: .data.serial_number, revocation_time: .data.revocation_time}'
```

If a client certificate is suspected compromised, revoke it first and rotate afterwards. Revoking a certificate does not delete KMIP objects created by that client; handle keys separately (section 3). Updating the role (`tls_client_ttl`, key type/bits) affects only newly issued certificates, not ones already issued.

## 3. Rotate and revoke KMIP managed keys inside a scope

KMIP keys are created, rotated, and destroyed by **KMIP protocol operations** from a KMIP client, not by Vault CLI writes. The role in the client certificate must allow the operation:

- `operation_rekey` for key rotation (Rekey),
- `operation_revoke` for key revocation (Revoke),
- `operation_destroy` for key destruction (Destroy).

In this example only the `payments/admin` role has `operation_all=true`; the `app` role intentionally does not. To rotate or revoke a key:

```bash
# 1. Issue a short-lived client certificate for the admin role (same flow as section 1,
#    using kmip/scope/payments/role/admin/credential/generate or /sign).
# 2. From a KMIP client configured with that certificate, locate the key by UID/name,
#    then call Rekey / Revoke / Destroy within the payments scope.
# 3. Revoke the admin client certificate once the key operation is done.
vault write kmip/scope/payments/role/admin/credential/revoke serial_number="<ADMIN_SERIAL>"
```

Protocol-level rotation produces a new key version or key UID and revokes the old one per your KMIP client's workflow. Enforce periodic rotation from the client side (scheduling and automation live in the KMIP client, since Vault exposes no CLI rekey operation for KMIP objects). If the whole scope must be discarded, see section 6.

## 4. Rotate named CAs and named listeners (Vault 2.0+)

The legacy KMIP CA created by the first `kmip/config` write is managed by Vault and cannot be imported or exported. On Vault 2.0+ you can run additional named CAs and listeners, for example to rotate trust anchors without downtime:

```bash
# Inspect existing named CAs and listeners.
vault list kmip/ca || true
vault list kmip/listener || true
vault read kmip/ca/<name> || true
vault read kmip/listener/<name> || true

# Create a replacement named CA with fresh key material (24h client cert TTLs are
# governed by the role; the CA TTL here bounds the CA certificate itself).
vault write kmip/ca/<new-ca-name>/generate key_type=rsa key_bits=2048 ttl=8760h

# Create a listener that uses the new CA on a separate port, e.g. from config/kmip-named-listener.json.
vault write kmip/listener/<new-listener-name> ca=<new-ca-name> \
  address=0.0.0.0:5697 \
  server_hostnames="<KMIP_SERVER_HOSTNAME>" \
  server_ips="<VAULT_NODE_IP>" \
  tls_min_version=tls12

# Issue client certificates under roles that reference the new CA (role field ca=<new-ca-name>),
# migrate clients to the new port, then remove the old listener and CA:
vault delete kmip/listener/<old-listener-name>
vault delete kmip/ca/<old-ca-name>
```

Deleting a CA that roles or listeners still reference fails; update those roles/listeners first. An imported CA (`vault write kmip/ca/<name>/import ca_pem=@ca.pem scope_name=... role_name=...`) can be rotated only by creating a new named CA and repeating the import with a fresh certificate.

## 5. Revoke tokens and leases

KMIP issues **no Vault leases** (the client certificates are the time-limited credential; revoke them in section 2). Vault tokens are used only for the management API — the operator token and the credential-broker token:

```bash
vault token revoke "$BROKER_TOKEN"

# Or by accessor, without holding the token value:
# vault list -format=json auth/token/accessors
# vault token revoke -mode=accessor "<ACCESSOR>"
```

## 6. Remove roles and scopes

```bash
# Delete roles first (dependency-safe order).
vault delete kmip/scope/payments/role/app
vault delete kmip/scope/payments/role/admin
vault list kmip/scope/payments/role || true

# Delete the scope. If KMIP managed objects exist in the scope, the delete is
# rejected unless force=true is supplied; force=true destroys every object.
vault delete kmip/scope/payments force=true
vault list kmip/scope || true
```

Removing the scope destroys its keys, roles, and issued client certificates. Clients still holding certificates from that scope can no longer authenticate because the listener validates against the scope/role state.

## 7. Delete the ACL policies

```bash
vault policy delete kmip-key-service
vault policy delete kmip-admin
vault list sys/policies/acl | grep -E 'kmip-admin|kmip-key-service' || echo "kmip policies removed"
```

## 8. Disable the mount, verify removal, shred local artefacts

Disabling the mount is the final, irreversible cleanup: it stops the KMIP listener and destroys the legacy KMIP CA, scopes, keys, and client certificates.

```bash
vault secrets disable kmip/
vault secrets list -format=json | grep -c '"kmip/"' || echo "kmip/ mount is gone"

# Read-only verification after teardown reports the missing objects; expected.
bash verify.sh || true
```

Remove local credential artefacts from every host that held them, and confirm no copies remain in downloads, temp, or backup folders:

```bash
rm -f "<CLIENT_KEY_PATH>" "<CLIENT_CERT_PATH>" "<CLIENT_CA_CHAIN_PATH>" "<CSR_PATH>"
rm -f ./kmip-app-credential.json ./kmip-app-credential-new.json
```

On hosts where Vault CLI command history is recorded, clear any line that echoed a serial number only if your policy treats serials as sensitive; private keys, certificates, and CA chains were never printed by these procedures, so no shell history scrub is needed for key material.
