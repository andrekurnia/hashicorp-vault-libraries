# auth/cert — rotate, revoke and tear down

Every command below is destructive or changes trust by design. Run them deliberately with an
operator token (the root token in the local walkthrough). Export `VAULT_ADDR` and `VAULT_CACERT`
(and `WORK` for the local lab files) first; `VAULT_TOKEN` must hold `cert-admin` or root.

## 1. Rotate the client certificate

Cert auth has no password or secret stored per client: the client certificate **is** the
credential. Rotate it where it is issued:

- Short-lived certificates (recommended): issue a new certificate from your CA or from Vault's
  [PKI secrets engine](../../secrets/pki/README.md), deploy it, let the old one expire.
- If the allowed subject changes (new CN or SAN), update the role in place:

```bash
vault write auth/cert/certs/dev-web \
  display_name="dev-web" \
  token_policies="cert-login" \
  certificate=@"$WORK/ca.crt" \
  allowed_common_names="<NEW_COMMON_NAME>" \
  allowed_uri_sans="<NEW_URI_SAN>" \
  token_ttl=1h \
  token_max_ttl=4h
```

Tokens already issued are unaffected by a role change; revoke them in section 4 if needed.

## 2. Rotate the trusted CA

```bash
# Option A: replace the CA certificate on the role (clients signed by the old CA stop working).
vault write auth/cert/certs/dev-web \
  display_name="dev-web" \
  token_policies="cert-login" \
  certificate=@"<NEW_CA_CERT_FILE>" \
  allowed_common_names="dev-client" \
  allowed_uri_sans="spiffe://local-lab/ns/dev/sa/web" \
  token_ttl=1h \
  token_max_ttl=4h

# Option B: accept both CAs during the transition by writing a bundle (old + new CA in one PEM),
# then drop the old CA from the bundle once every client has moved.
```

Verify the stored certificate changed (the read returns the public CA certificate only):

```bash
vault read auth/cert/certs/dev-web
```

## 3. Revoke certificates with a CRL (or OCSP)

CRLs are matched by **serial number only**. Publish a CRL under any name you choose:

```bash
# Static CRL file (PEM). Use a bundle with several CRLs if serials could collide across CAs.
vault write auth/cert/crls/local-ca crl=@"<CRL_FILE>.pem"

# Or point Vault at a CRL distribution URL it can fetch.
vault write auth/cert/crls/local-ca url="<CRL_DISTRIBUTION_URL>"

vault list auth/cert/crls
vault read auth/cert/crls/local-ca

# Remove a CRL you no longer need.
vault delete auth/cert/crls/local-ca
```

OCSP can be enabled per role (`ocsp_enabled=true`, optional `ocsp_servers_override`); Vault then
queries the OCSP responder at login time.

## 4. Revoke tokens issued through cert login

```bash
# List token accessors (requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | jq -r '.[]'

# Revoke by accessor — no need to know the token value.
vault token revoke -accessor "<ACCESSOR>"

# Revoke every token minted by the cert auth mount, immediately.
vault token revoke -prefix "auth/cert/login"
```

## 5. Remove roles and the mount

```bash
# Remove one trusted CA role.
vault delete auth/cert/certs/dev-web
vault list auth/cert/certs

# Or disable the whole mount: deletes every role and CRL and revokes all issued tokens.
vault auth disable cert/

# Confirm the mount is gone.
vault auth list
```

## 6. Delete the policies

```bash
vault policy delete cert-login
vault policy delete cert-admin

# Confirm.
vault policy list
```

## 7. Stop the local server and remove generated keys

```bash
# Remove the operator token from the shell.
unset VAULT_ADDR VAULT_TOKEN VAULT_CACERT ROOT_TOKEN

# If `vault login -method=cert` stored the client token in the CLI token helper, remove it.
rm -f ~/.vault-token
```

Press `Ctrl+C` in the terminal running `vault server -config="$WORK/vault.hcl"`. Storage was in
memory, so every role, CRL, policy and token disappears with the process.

Finally delete the lab CA, server and client private keys (they are throwaway test material):

```bash
# Double-check the directory before deleting it.
echo "$WORK"
ls "$WORK"
rm -rf "${WORK:-/tmp/vault-cert-auth}"
```
