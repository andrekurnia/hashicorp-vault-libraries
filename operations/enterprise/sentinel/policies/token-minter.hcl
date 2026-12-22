# policies/token-minter.hcl
# Vault Enterprise ACL policy for automation that needs to mint short-lived
# child tokens. It is used together with the restrict-token-policies RGP:
# the ACL layer (with sudo) allows calling auth/token/create for any policy
# set, while the RGP attached to the same token restricts which policy names
# the child tokens may actually request.

# Create child tokens through the default token creation endpoint; the sudo
# capability lets the caller request policies it does not itself hold, and
# exactly that sudo grant is what the restrict-token-policies RGP constrains.
path "auth/token/create" {
  capabilities = ["update", "sudo"]
}

# Create child tokens through a named token role (auth/token/create/<role>);
# sudo is granted for the same reason as above, with the RGP as the guardrail.
path "auth/token/create/*" {
  capabilities = ["update", "sudo"]
}

# Look up the minter token's own metadata.
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

# Renew the minter token within its TTL.
path "auth/token/renew-self" {
  capabilities = ["update"]
}
