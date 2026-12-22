# Login policy for machines that authenticate with TLS client certificates.
# Attach it to the cert role; every token minted at auth/cert/login carries exactly these grants.
# Workload policies (what the machine may read) are separate files attached alongside this one,
# for example: token_policies="cert-login,app-read-config".

# Login endpoint of the cert auth method mounted at auth/cert/.
# Clients POST here over a TLS connection that presents their client certificate.
path "auth/cert/login" {
  capabilities = ["create", "update"]
}
