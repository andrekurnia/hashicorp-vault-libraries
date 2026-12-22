# Login policy for Azure workloads that authenticate with the Azure auth method.
# Attach it to the Azure auth role; every token minted at auth/azure/login carries these grants.
# Workload policies (what the workload may read) are separate files attached alongside this one,
# for example: token_policies="azure-login,app-read-config".

# Login endpoint of the Azure auth method mounted at auth/azure/.
# The workload posts a Microsoft Entra ID (Azure AD) managed-identity JWT here.
path "auth/azure/login" {
  capabilities = ["create", "update"]
}
