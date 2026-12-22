# approle-login — least-privilege policy for identities that perform an AppRole login.
#
# What it allows: exactly one call, POST auth/approle/login, which trades a role_id +
# secret_id pair for a Vault token. Nothing else is readable, writable or listable.
#
# Who needs it: a client that must log in on behalf of a workload (for example a
# bootstrap or launcher token used by a one-shot job). Vault Agent's own AppRole
# auto-auth login is unauthenticated, so the token the agent receives never carries
# this policy; that token only carries app-read-config.hcl.
#
# TTLs belong on the role, never in a policy (see examples/basic/README.md, Step 3).

# AppRole login endpoint: the single write-capable path this identity may call.
path "auth/approle/login" {
  capabilities = ["create", "update"]
}
