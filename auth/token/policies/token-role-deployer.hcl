# Token role delegation policy: lets a non-root caller mint tokens against the
# "deployer" token role with `vault token create -role=deployer`.
# The role (auth/token/roles/deployer) itself bounds what may be minted:
# allowed_policies, token_type, orphan=false, token_explicit_max_ttl and
# token_num_uses. No sudo is granted or needed here.

# Create/update a token against the "deployer" token role. This is the exact ACL
# path Vault checks for the role-based create endpoint (POST auth/token/create/deployer).
path "auth/token/create/deployer" {
  capabilities = ["create", "update"]
}

# Read the role definition so the caller can discover its limits before minting.
# Reading a token role returns configuration only, never a token value.
path "auth/token/roles/deployer" {
  capabilities = ["read"]
}
