# Login policy for AWS workloads that authenticate with the AWS IAM auth method.
# Attach it to the AWS auth role; every token minted at auth/aws/login carries exactly these grants.
# Workload policies (what the workload may read) are separate files attached alongside this one,
# for example: token_policies="aws-login,app-read-config".

# Login endpoint of the AWS auth method mounted at auth/aws/.
# The IAM method posts a SigV4-signed sts:GetCallerIdentity request here for Vault to validate.
path "auth/aws/login" {
  capabilities = ["create", "update"]
}
