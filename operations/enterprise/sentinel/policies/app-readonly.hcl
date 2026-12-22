# policies/app-readonly.hcl
# Vault Enterprise least-privilege application policy for the Sentinel
# walkthrough.
#
# Used for tokens that may also carry the restrict-token-ttl and/or
# restrict-token-policies RGPs (RGPs are attached to tokens by name, exactly
# like ACL policies). The ACL layer only allows reading the application's own
# production secrets; Sentinel adds the TTL and token-minting guardrails on
# top.

# Read the application's own production KV v2 values.
path "secret/data/prod/app/*" {
  capabilities = ["read"]
}

# Read and list KV v2 version metadata for the application's own prefix.
path "secret/metadata/prod/app/*" {
  capabilities = ["read", "list"]
}

# Look up the token's own metadata.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Renew the token within its TTL and max TTL.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
