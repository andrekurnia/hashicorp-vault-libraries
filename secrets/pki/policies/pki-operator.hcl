# PKI operator policy for the intermediate mount (pki_int/).
# Day-to-day CA operations: inspect the role and issuer, list stored serials, revoke
# certificates, read the CRL and run tidy. It does NOT allow issuing certificates and
# does NOT touch the root mount (pki/) or create/modify roles or issuers.

# Read the issuing role to confirm TTLs and allowed domains before troubleshooting.
path "pki_int/roles/web" {
  capabilities = ["read"]
}

# Read the mount's default issuer (usage modes, serial, not_after, chain info).
path "pki_int/issuer/default" {
  capabilities = ["read"]
}

# Read the named intermediate issuer explicitly (issuer ref "int-2026", see examples/basic).
path "pki_int/issuer/int-2026" {
  capabilities = ["read"]
}

# List issuer references configured on the intermediate mount.
path "pki_int/issuers" {
  capabilities = ["list"]
}

# List stored certificate serial numbers (certs issued with no_store=false).
path "pki_int/certs" {
  capabilities = ["list"]
}

# Revoke a certificate by serial number or PEM (updates CRL / OCSP responder).
path "pki_int/revoke" {
  capabilities = ["update"]
}

# Read the CRL (JSON) of the mount to confirm a serial is listed after revocation.
path "pki_int/cert/crl" {
  capabilities = ["read"]
}

# Start a tidy run on the intermediate mount (cleans expired certs / old revocations).
path "pki_int/tidy" {
  capabilities = ["update"]
}

# Read the status/progress of the last tidy run.
path "pki_int/tidy-status" {
  capabilities = ["read"]
}

# Read which issuer is currently the mount default.
path "pki_int/config/issuers" {
  capabilities = ["read"]
}
