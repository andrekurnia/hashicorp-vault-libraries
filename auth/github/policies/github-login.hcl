# Login policy for GitHub-based logins through the GitHub auth method.
# The GitHub auth method does not take a role: a successful login gets the policies from
# auth/github/config `token_policies` plus the team/user identity mappings (auth/github/map/...).
# This policy only grants the login call itself; workload read policies are separate files
# attached through the team/user maps, for example value="github-login,app-read-config".

# Login endpoint of the GitHub auth method mounted at auth/github/.
# The client posts a GitHub personal access token (PAT) here; Vault resolves the org membership.
path "auth/github/login" {
  capabilities = ["create", "update"]
}
