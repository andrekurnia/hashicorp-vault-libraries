# PKI — rotate, revoke and tear down

Two different lifecycle problems are covered here: **certificates** (revoke the leaf, renew or
re-issue) and **CAs** (rotate an issuer by creating a new one, never by editing the old one).
Every command below assumes the walkthrough in [`examples/basic/README.md`](examples/basic/README.md)
was run from `secrets/pki` with `VAULT_ADDR` and `VAULT_TOKEN` exported. Destructive steps need
an operator token (`pki-operator` / `pki-root-signer` or root on a throwaway dev server).

## 1. Rotate a leaf certificate (planned renewal)

Preferred: let the client re-issue on a schedule shorter than the leaf TTL (Vault generates a
fresh key and serial each time), or renew the existing lease up to the role's `max_ttl` (720h).

```bash
# Re-issue with the same role (24h default TTL, new key + serial).
vault write -field=serial_number pki_int/issue/web common_name="app.example.com" ttl="24h"

# Or renew the existing lease if you recorded its lease_id (capped by role max_ttl=720h).
vault lease renew "<LEASE_ID>"
```

## 2. Revoke a certificate

```bash
# By serial number (from the issue response).
vault write pki_int/revoke serial_number="<SERIAL_NUMBER>"

# Or by presenting the PEM certificate itself.
vault write pki_int/revoke certificate=@leaf.pem

# With an explicit reason code (optional).
vault write pki_int/revoke serial_number="<SERIAL_NUMBER>" revocation_reason=4

# Or revoke through the issuance lease.
vault lease revoke "<LEASE_ID>"

# Confirm the serial now appears in the CRL (PEM CRL is served unauthenticated).
curl -s "$VAULT_ADDR/v1/pki_int/crl/pem" > crl.pem
openssl crl -in crl.pem -noout -text | grep -E "Serial Number|Revocation Date|Next Update" | head -n 9

# And ask OCSP for the serial's status.
openssl ocsp -no_nonce -issuer issuing_ca.pem -CAfile ca_chain.pem -cert leaf.pem \
  -text -url "$VAULT_ADDR/v1/pki_int/ocsp" | grep -E "leaf.pem|Cert Status|Revocation Time"
```

If the CRL looks stale, force a rebuild with `vault read pki_int/crl/rotate` (privileged: needs a
root or sudo-level token on many versions) or enable periodic rebuilding (Vault 1.12+) with
`vault write pki_int/config/crl auto_rebuild=true`.

## 3. Rotate the intermediate CA (create a new issuer, keep the root)

A CA certificate cannot be edited in place. Rotation means: new key + new CSR -> root signs it
-> install as a **new issuer** -> make it the default -> retire the old issuer after the last
leaf it issued has expired.

```bash
# 1. New intermediate key + CSR (5-year TTL).
vault write -field=csr pki_int/intermediate/generate/internal \
  common_name="<ORG> Intermediate Authority 2027" ttl=43800h > pki_int_2027.csr

# 2. Root signs the new CSR (run with a pki-root-signer token / break-glass).
vault write -field=certificate pki/root/sign-intermediate \
  csr=@pki_int_2027.csr format=pem_bundle ttl=43800h > pki_int_2027.crt

# 3. Install it as an additional issuer on pki_int (the old issuer stays for CRL/OCSP).
vault write pki_int/intermediate/set-signed certificate=@pki_int_2027.crt

# 4. List issuers, name the new one "int-2027" (set-signed only takes the certificate, so the
#    issuer is identified by its generated id first), then switch the mount default to it.
vault list pki_int/issuers
vault patch pki_int/issuer/<NEW_ISSUER_ID> issuer_name=int-2027
vault write pki_int/config/issuers default=int-2027

# 5. Freeze the old issuer: keep CRL/OCSP signing only, stop issuing with it.
#    Use PATCH so the other issuer fields (name, leaf_not_after_behavior, ...) are preserved.
vault patch pki_int/issuer/int-2026 usage="read-only,crl-signing,ocsp-signing"
vault read pki_int/config/issuers
```

Update `pki_int/config/urls` if the AIA/CRL endpoints change, and re-issue all leaves against
the new default issuer. Once every certificate from `int-2026` has expired (or been revoked and
dropped by tidy), delete the old issuer (`vault delete pki_int/issuer/int-2026`, operator/root only).

## 4. Rotate the root CA (rare, planned, expensive)

Rotation of the root requires every trust store to trust the new root, so treat it as a
project: generate a new root issuer (e.g. `root-2036`), sign a fresh intermediate with it,
distribute the new root CA certificate to all clients, switch clients over, then retire the old
root issuer after the old intermediate's leaves are gone.

```bash
# New root on the root mount (creates an additional issuer, does not delete the old one).
vault write -field=certificate pki/root/generate/internal \
  common_name="<ORG> Root CA 2036" issuer_name="root-2036" ttl=87600h key_type=rsa key_bits=4096 > root_ca_2036.pem

# Make the new root the default issuer for future sign-intermediate calls.
vault write pki/config/issuers default=root-2036

# List root issuers, then stop using the old root for new signatures (PATCH keeps other fields).
vault list pki/issuers
vault patch pki/issuer/root-2026 usage="read-only,crl-signing,ocsp-signing"
```

## 5. Clean up certificates and CRLs (tidy)

```bash
# Remove expired/revoked certificates outside the safety buffer; status is read-only.
vault write pki_int/tidy tidy_cert_store=true tidy_revoked_certs=true
vault read pki_int/tidy-status | grep -E '"(state|error|tidy_cert_store|tidy_revoked_certs)"' || true

# Rebuild the CRL immediately if needed (privileged on many versions).
vault read pki_int/crl/rotate
```

For periodic tidying on Vault 1.15+, configure `pki_int/config/auto-tidy` instead of relying
on manual runs.

## 6. Revoke tokens and leases

```bash
# Revoke the scoped issuance token created in the walkthrough.
vault token revoke "$PKI_TOKEN"

# Revoke by accessor (list requires sudo on auth/token/accessors).
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<ACCESSOR>"

# Revoke every issuance lease of one role in one go: the certificates are revoked with them.
vault lease revoke -prefix pki_int/issue/web
```

`vault lease revoke -prefix pki_int/issue/web` is useful for an emergency stop: every leaf
issued through the `web` role whose lease is still tracked gets revoked in one call.

## 7. Remove roles, issuers, mounts and policies

Disable the intermediate before the root, and never leave an issuing mount you are not using.

```bash
# Remove the issuing role.
vault delete pki_int/roles/web

# Disable the intermediate mount (removes its issuers, certs, CRL and leases).
vault secrets disable pki_int/

# Disable the root mount (only when the whole CA hierarchy is being retired).
vault secrets disable pki/

# Remove the policies.
vault policy delete pki-app-issue
vault policy delete pki-operator
vault policy delete pki-root-signer
```

## 8. Verification of removal

```bash
# Mounts gone?
for m in pki/ pki_int/; do
  vault secrets list -format=json | grep -q "\"$m\"" && echo "[FAIL] $m still present" || echo "[OK] $m disabled"
done

# Policies gone?
for p in pki-app-issue pki-operator pki-root-signer; do
  vault policy list | grep -qx "$p" && echo "[FAIL] policy $p still present" || echo "[OK] policy $p removed"
done

# Token gone? (Expect "invalid token" / permission denied.)
VAULT_TOKEN="$PKI_TOKEN" vault token lookup 2>&1 || true

# No live issuance leases left for the web role (expect empty / "No leases found").
vault list sys/leases/lookup/pki_int/issue/web 2>&1 || true
```

## 9. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`. Because storage is in memory, the
CA keys, certificates, policies, tokens and root token are discarded with the process. Lab
files written to the working directory (`root_ca.pem`, `pki_int.csr`, `pki_int.crt`, `leaf.json`,
`leaf.pem`, `issuing_ca.pem`, `ca_chain.pem`, `crl.pem`, `root_ca_2036.pem`, `pki_int_2027.*`)
contain no CA private keys, but delete them anyway once you are done:

```bash
unset VAULT_TOKEN VAULT_ADDR PKI_TOKEN
rm -f root_ca.pem root_ca_2036.pem pki_int.csr pki_int.crt pki_int_2027.csr pki_int_2027.crt \
      leaf.json leaf.pem issuing_ca.pem ca_chain.pem crl.pem /tmp/pki-web.token
```
