# Login policy for GCP workloads that authenticate with the GCP auth method.
# Attach it to the GCP auth role; every token minted at auth/gcp/login carries exactly these grants.
# Workload policies (what the workload may read) are separate files attached alongside this one,
# for example: token_policies="gcp-login,app-read-config".

# Login endpoint of the GCP auth method mounted at auth/gcp/.
# IAM-type logins post a service-account-signed JWT; GCE-type logins post an instance identity token.
path "auth/gcp/login" {
  capabilities = ["create", "update"]
}
