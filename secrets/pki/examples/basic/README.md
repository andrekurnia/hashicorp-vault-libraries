# PKI — basic runnable walkthrough

Ordered walkthrough for an internal two-tier CA: root on `pki/`, intermediate on `pki_int/`,
one issuing role (`web`), certificate issuance (Vault-held key and client CSR), revocation,
CRL/OCSP inspection, issuer administration, tidy, optional ACME directory, then the
least-privilege policies from [`../../policies/`](../../policies/) tested with a scoped token.

All TTLs are explicit: root `87600h` (10y), intermediate `43800h` (5y), leaf role `ttl="24h"`
and `max_ttl="720h"` (30d).

> **Environment:** every command below runs against a **fresh `vault server -dev` — in-memory,
> local development only**. CA keys, certificates, policies and tokens live in RAM and vanish
> when the process stops. Never use `-dev` for anything real; on production Vault keep the
> root mount offline/break-glass as described in [`../../README.md`](../../README.md).

## 0. Start the lab server

Terminal A:

```bash
# In-memory, local development only: data is discarded when this process exits.
vault server -dev -dev-root-token-id="<DEV_ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

Terminal B:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"   # the local dev server only
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
vault status                                 # initialized, unsealed, version 1.15+
cd secrets/pki                               # run the remaining commands from this folder
```

## 1. Root CA mount (`pki/`) — 10-year root, administrative only

```bash
vault secrets enable -path=pki pki
vault secrets tune -default-lease-ttl=87600h -max-lease-ttl=87600h pki

# Generate an internal root (private key never leaves Vault) and save the public cert.
vault write -field=certificate pki/root/generate/internal \
  common_name="<ORG> Root CA" issuer_name="root-2026" \
  ttl=87600h key_type=rsa key_bits=4096 > root_ca.pem

# AIA / CRL URLs encoded into certificates signed by the root.
vault write pki/config/urls \
  issuing_certificates="$VAULT_ADDR/v1/pki/ca" \
  crl_distribution_points="$VAULT_ADDR/v1/pki/crl"

openssl x509 -in root_ca.pem -noout -subject -issuer -dates
```

## 2. Intermediate CA mount (`pki_int/`) — 5-year intermediate, the issuing CA

```bash
vault secrets enable -path=pki_int pki
vault secrets tune -default-lease-ttl=24h -max-lease-ttl=43800h pki_int

# 2a. Intermediate key + CSR (key stays inside Vault, issuer name "int-2026", TTL 43800h).
vault write -field=csr pki_int/intermediate/generate/internal \
  common_name="<ORG> Intermediate Authority" issuer_name="int-2026" ttl=43800h > pki_int.csr

# 2b. Root signs the intermediate CSR (bundle = intermediate + root).
vault write -field=certificate pki/root/sign-intermediate \
  csr=@pki_int.csr format=pem_bundle ttl=43800h > pki_int.crt

# 2c. Install the signed intermediate into pki_int/ (becomes the mount's default issuer).
vault write pki_int/intermediate/set-signed certificate=@pki_int.crt

# 2d. AIA / CRL / OCSP URLs for every certificate issued by the intermediate.
vault write pki_int/config/urls \
  issuing_certificates="$VAULT_ADDR/v1/pki_int/ca" \
  crl_distribution_points="$VAULT_ADDR/v1/pki_int/crl" \
  ocsp_servers="$VAULT_ADDR/v1/pki_int/ocsp"
```

## 3. Issuing role `web` — 24h default, 720h max, `*.example.com` only

```bash
vault write pki_int/roles/web \
  allowed_domains="example.com" allow_subdomains=true allow_bare_domains=false \
  allow_glob_domains=false allow_wildcard_certificates=false allow_any_name=false \
  enforce_hostnames=true allow_ip_sans=false server_flag=true client_flag=true \
  key_type="ec" key_bits=256 ttl="24h" max_ttl="720h" require_cn=true no_store=false

# JSON equivalent (same fields) from the config folder:
#   curl -s -H "X-Vault-Token: $VAULT_TOKEN" -X POST -d @config/role-web.json "$VAULT_ADDR/v1/pki_int/roles/web"
vault read pki_int/roles/web | grep -E '"(allowed_domains|allow_subdomains|ttl|max_ttl|key_type|no_store)"'
```

## 4. Issue a leaf certificate (Vault generates the key)

```bash
vault write pki_int/issue/web common_name="app.example.com" ttl="24h" > leaf.json

# Inspect WITHOUT printing the private key (leaf.json contains data.private_key).
jq -r '.data.serial_number' leaf.json
jq -r '.data.certificate' leaf.json > leaf.pem
jq -r '.data.issuing_ca' leaf.json > issuing_ca.pem
jq -r '.data.ca_chain[]' leaf.json > ca_chain.pem
openssl x509 -in leaf.pem -noout -subject -issuer -dates
openssl verify -CAfile root_ca.pem -untrusted ca_chain.pem leaf.pem
```

The issue response is a **lease**: `lease_id`, `lease_duration` (86400s for `ttl="24h"`),
`renewable: true`. Renew it with `vault lease renew "<LEASE_ID>"` (capped by `max_ttl="720h"`).

## 5. Sign a client-generated CSR (key never sent to Vault)

```bash
# Generates an EC key + CSR with openssl, POSTs the CSR to pki_int/sign/web, verifies the result.
bash config/enroll-openssl.sh app.example.com
```

For the raw API shape see `sign` in [`../../config/enroll-openssl.sh`](../../config/enroll-openssl.sh):
`POST /v1/pki_int/sign/web` with `{"csr": "<PEM>", "common_name": "app.example.com", "ttl": "24h"}`.

## 6. Revoke a certificate and inspect CRL + OCSP

```bash
SERIAL="$(jq -r '.data.serial_number' leaf.json)"

# Revoke by serial (updates the CRL and makes OCSP answer "revoked").
vault write pki_int/revoke serial_number="$SERIAL"

# Inspect the CRL: the revoked serial must be listed.
curl -s "$VAULT_ADDR/v1/pki_int/crl/pem" > crl.pem
openssl crl -in crl.pem -noout -text | grep -E "Last Update|Next Update|Serial Number" | head -n 6

# Optional: ask the OCSP responder directly (the responder is POST /v1/pki_int/ocsp).
openssl ocsp -no_nonce -issuer issuing_ca.pem -CAfile ca_chain.pem -cert leaf.pem \
  -text -url "$VAULT_ADDR/v1/pki_int/ocsp" | grep -E "leaf.pem|Cert Status|Revocation Time"
```

## 7. Issuer administration

```bash
vault list pki_int/issuers                                     # issuer ids in the intermediate mount
vault read pki_int/issuer/default | grep -E '"(issuer_name|serial_number|not_after|usage)"'
vault read pki_int/config/issuers                              # which issuer is the mount default
vault list pki_int/certs | head -n 5                           # stored serials (no_store=false)
```

## 8. Tidy the certificate store

```bash
vault write pki_int/tidy tidy_cert_store=true tidy_revoked_certs=true
vault read pki_int/tidy-status | grep -E '"(state|tidy_cert_store|tidy_revoked_certs|error)"' || true
```

## 9. Optional: ACME directory (Vault 1.14+)

```bash
# ACME needs the mount tuned to pass these response headers through, a cluster path, a role
# with no_store=false (ours is), and ACME enabled with EAB required.
vault secrets tune \
  -allowed-response-headers=Link -allowed-response-headers=Location -allowed-response-headers=Replay-Nonce pki_int/
vault write pki_int/config/cluster path="$VAULT_ADDR/v1/pki_int"
vault write pki_int/config/acme enabled=true allowed_roles="web" \
  default_directory_policy="role:web" eab_policy="always-required"

vault read pki_int/config/acme | grep -E '"(enabled|allowed_roles|default_directory_policy|eab_policy)"'
curl -s "$VAULT_ADDR/v1/pki_int/acme/directory" | jq -r 'keys[]'
```

## 10. Apply the policies and test with a scoped token

```bash
vault policy write pki-app-issue    policies/pki-app-issue.hcl
vault policy write pki-operator     policies/pki-operator.hcl
vault policy write pki-root-signer  policies/pki-root-signer.hcl

vault token create -policy=pki-app-issue -ttl=15m -display-name=pki-web -field=token > /tmp/pki-web.token
export PKI_TOKEN="$(cat /tmp/pki-web.token)"

# Allowed: issue with the web role and read the CA chain.
VAULT_TOKEN="$PKI_TOKEN" vault write -field=serial_number pki_int/issue/web common_name="api.example.com" ttl="1h"
VAULT_TOKEN="$PKI_TOKEN" vault token capabilities pki_int/issue/web           # [create update]
# Denied: revoke, tidy, role changes, root operations.
VAULT_TOKEN="$PKI_TOKEN" vault token capabilities pki_int/revoke             # [deny]
VAULT_TOKEN="$PKI_TOKEN" vault token capabilities pki/root/sign-intermediate # [deny]
```

## 11. Verify, rotate and tear down

```bash
bash verify.sh                                  # read-only: mounts, role, issuers, capabilities
```

- Rotation (new intermediate as a new issuer, root rotation), revocation and full teardown:
  [`../../rotate-revoke.md`](../../rotate-revoke.md)
- Read-only checks for the finished lab: [`../../verify.sh`](../../verify.sh)

## Optional: Terraform equivalent

[`../../config/pki.tf`](../../config/pki.tf) builds the same hierarchy: root mount
(`max_lease_ttl_seconds=315360000`), intermediate mount, `vault_pki_secret_backend_role.web`
(`ttl=86400`, `max_ttl=2592000`), URL config and policies.

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<DEV_ROOT_TOKEN>"
export TF_VAR_vault_addr="$VAULT_ADDR"
export TF_VAR_pki_url="$VAULT_ADDR"
terraform init && terraform apply
```

## What just happened

1. **Two-tier CA** — the root (`pki/`, 10y) only signed the intermediate CSR; the intermediate
   (`pki_int/`, 5y) is the mount that issues and revokes leaf certificates.
2. **Issuer names** — `root-2026` and `int-2026` identify the CA objects; paths without an
   issuer segment (`pki_int/issue/web`, `pki_int/revoke`, `pki_int/cert/crl`) act on the mount's
   default issuer (`vault read pki_int/config/issuers`).
3. **Role constraints** — `web` allowed only subdomains of `example.com` (no bare domain, no
   wildcards, no IP SANs, hostnames enforced), with `ttl=24h` and `max_ttl=720h`; TTL and names
   are validated by the role, not by the caller.
4. **Two issuance styles** — `issue/web` returned cert + private key + chain once (Vault held
   the key); `sign/web` accepted a CSR and never saw the private key. Both are leases, capped by
   `max_ttl`.
5. **Revocation** — `pki_int/revoke` recorded the serial; the CRL served at
   `pki_int/crl/pem` listed it and the OCSP responder (`POST pki_int/ocsp`) answered for it.
6. **Tidy** — removed expired/revoked entries beyond the safety buffer; run it on a schedule
   (or enable `config/auto-tidy` on Vault 1.15+).
7. **ACME (optional)** — `pki_int/acme/directory` exposed the ACME endpoints for role `web`
   with external account binding required (Vault 1.14+).
8. **Policies** — application tokens can only issue/sign with `web`; operators revoke/tidy;
   `pki/root/sign-intermediate` is reserved for the offline root signer.
