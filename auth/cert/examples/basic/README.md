# auth/cert — basic walkthrough (local TLS listener, client certificate login)

This walkthrough runs against a throwaway Vault server with **in-memory storage** and a **local
test CA you generate yourself**. It is **local development only**: everything disappears when the
process exits, and the certificates are for `127.0.0.1` only. Nothing here touches a real cluster,
a corporate PKI or production data.

Run every command from this directory (`auth/cert/examples/basic/`) so the relative paths to
`../../policies/` resolve.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`).
- `openssl` 1.1.1+ on `PATH` (Linux, macOS or Git Bash on Windows).
- `jq` optional (used for parsing in a few spots).
- A free local port `8200`. Clear any existing Vault environment first:
  ```bash
  unset VAULT_ADDR VAULT_TOKEN VAULT_CACERT
  ```

## Step 1 — generate a local CA, server certificate and client certificate

Certificate auth needs TLS: client certificates are presented during the TLS handshake. The keys
stay under `$WORK` (a temporary directory) and are never committed.

```bash
export WORK="${WORK:-/tmp/vault-cert-auth}"
mkdir -p "$WORK"

# 1a. Local CA (private key stays in $WORK).
openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
  -keyout "$WORK/ca.key" -out "$WORK/ca.crt" \
  -subj "/CN=vault-cert-auth-local-ca"

# 1b. Vault server certificate for 127.0.0.1 (SAN IP + serverAuth EKU).
openssl req -newkey rsa:2048 -nodes \
  -keyout "$WORK/server.key" -out "$WORK/server.csr" \
  -subj "/CN=127.0.0.1"
openssl x509 -req -in "$WORK/server.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
  -days 2 -out "$WORK/server.crt" \
  -extfile <(printf "subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n")

# 1c. Client certificate CN=dev-client with clientAuth EKU and a URI SAN.
openssl req -newkey rsa:2048 -nodes \
  -keyout "$WORK/client.key" -out "$WORK/client.csr" \
  -subj "/CN=dev-client"
openssl x509 -req -in "$WORK/client.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
  -days 2 -out "$WORK/client.crt" \
  -extfile <(printf "extendedKeyUsage=clientAuth\nsubjectAltName=URI:spiffe://local-lab/ns/dev/sa/web\n")
```

## Step 2 — write a server config with TLS and client certificates enabled

```bash
cat > "$WORK/vault.hcl" <<EOF
# IN-MEMORY, LOCAL DEVELOPMENT ONLY.
storage "inmem" {}

listener "tcp" {
  address     = "127.0.0.1:8200"
  tls_disable = false

  tls_cert_file = "$WORK/server.crt"
  tls_key_file  = "$WORK/server.key"

  # Required for cert auth: request a client certificate on every TLS connection.
  tls_disable_client_certs = false
}

disable_mlock = true
EOF
```

The same configuration is documented with placeholders in
[`../../config/vault-local-mtls.hcl`](../../config/vault-local-mtls.hcl).

## Step 3 — start the server, initialise and unseal it

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
vault server -config="$WORK/vault.hcl"
```

In a second shell (export the same `WORK` value you used in Step 1):

```bash
# Terminal 2
export WORK="${WORK:-/tmp/vault-cert-auth}"
export VAULT_ADDR="https://127.0.0.1:8200"
export VAULT_CACERT="$WORK/ca.crt"        # trust the local lab CA for the Vault listener

vault operator init -key-shares=1 -key-threshold=1
# Copy the printed "Unseal Key 1" and "Initial Root Token" into the placeholders below.
vault operator unseal "<UNSEAL_KEY>"
export VAULT_TOKEN="<ROOT_TOKEN>"
export ROOT_TOKEN="$VAULT_TOKEN"          # keep the operator token for later steps
vault status                              # Sealed: false, Storage: inmem
```

## Step 4 — write the policies and enable the cert auth method

```bash
vault policy write cert-login ../../policies/cert-login.hcl
vault policy write cert-admin ../../policies/cert-admin.hcl
vault policy list

vault auth enable cert
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h cert/
vault auth list -detailed
vault read sys/auth/cert/tune             # default_lease_ttl 1h, max_lease_ttl 4h
```

## Step 5 — register the trusted CA as a role with subject constraints

`allowed_common_names` and `allowed_uri_sans` are what stop "any certificate signed by this CA"
from logging in. Both constraints must match for the certificate to be accepted.

```bash
vault write auth/cert/certs/dev-web \
  display_name="dev-web" \
  token_policies="cert-login" \
  certificate=@"$WORK/ca.crt" \
  allowed_common_names="dev-client" \
  allowed_uri_sans="spiffe://local-lab/ns/dev/sa/web" \
  token_ttl=1h \
  token_max_ttl=4h

vault list auth/cert/certs                 # keys: [dev-web]
vault read auth/cert/certs/dev-web         # public CA certificate, constraints, token TTLs
```

Older guides show `policies=`, `ttl=` and `max_ttl=` on the same command; those names still work
as deprecated aliases of `token_policies`, `token_ttl` and `token_max_ttl`. The HTTP API payload
shape is in [`../../config/role-dev-web.json`](../../config/role-dev-web.json) — its `certificate`
field must hold the PEM body of the CA certificate, which is why the CLI uses `certificate=@file`.

## Step 6 — log in by presenting the client certificate

`VAULT_TOKEN` takes precedence over the CLI token helper, so unset it first; otherwise every later
command would keep using the operator token. The operator token stays in `ROOT_TOKEN`.

```bash
unset VAULT_TOKEN

# The client certificate and key are presented at the TLS layer; name selects the role.
vault login -method=cert \
  -client-cert="$WORK/client.crt" \
  -client-key="$WORK/client.key" \
  name=dev-web

vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"'
# policies includes "default" and "cert-login"; ttl is about 1h.

vault token capabilities auth/cert/login          # [create update]
vault token capabilities auth/cert/certs/dev-web  # [deny]
```

The `-ca-cert=<FILE>` flag shown in some examples is the Vault **listener** CA, not the client CA;
here the listener CA is already trusted through `VAULT_CACERT`.

## Step 7 — prove the constraint rejects other certificates from the same CA (optional)

```bash
# A second certificate signed by the SAME CA but with CN=other-client and no URI SAN.
openssl req -newkey rsa:2048 -nodes \
  -keyout "$WORK/other.key" -out "$WORK/other.csr" \
  -subj "/CN=other-client"
openssl x509 -req -in "$WORK/other.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
  -days 2 -out "$WORK/other.crt" \
  -extfile <(printf "extendedKeyUsage=clientAuth\n")

vault login -method=cert \
  -client-cert="$WORK/other.crt" \
  -client-key="$WORK/other.key" \
  name=dev-web
# Expected: the login is rejected (no token is issued) because the certificate does not match
# allowed_common_names / allowed_uri_sans. The valid session from Step 6 is unaffected.
```

## Step 8 — verify

Return to the operator token, then run the read-only checks and compare with the expected result
in [`../../verify.sh`](../../verify.sh):

```bash
export VAULT_TOKEN="$ROOT_TOKEN"
bash ../../verify.sh
```

## Step 9 — rotate / revoke / tear down

All rotation, revocation and teardown commands (delete the role, publish a CRL, revoke issued
tokens, disable the mount, delete policies, remove the generated keys, stop the server) are in
[`../../rotate-revoke.md`](../../rotate-revoke.md).

## What just happened (why it is designed this way)

- **The certificate is the credential.** No secret is sent to Vault; the TLS handshake proves
  possession of the client key. That makes cert auth a good fit for machine identity — but it also
  means the trust decision happens at login, so the role's constraints are the real access control.
- **`allowed_common_names` is critical.** Without any `allowed_*` constraint, Vault accepts **any**
  certificate signed by the configured CA. Anyone who can obtain a certificate from that CA (a
  developer, another service, a compromised workload) could log in. Pinning CN plus a URI SAN
  (workload identity) narrows the role to exactly the intended client.
- **Short TTLs:** the role issues tokens with `token_ttl=1h` and `token_max_ttl=4h`; the mount is
  tuned to 1h/4h as a ceiling. Short certificate lifetimes come from your CA, not from Vault.
- **Least privilege:** the token received by the client carries only `default` + `cert-login`
  (login path only). Workload read policies are attached separately when you define the role.
- **Why the role name matters:** Vault tried all roles only when `name` is omitted; naming
  `name=dev-web` binds the login to one role and one CA, so a certificate from another role's CA
  cannot be used by mistake.
