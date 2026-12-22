# Kubernetes login policy: grants the ability to exchange a Kubernetes service
# account JWT for a Vault token at auth/kubernetes/login.
# The login endpoint itself does not require a Vault token, so pods log in with
# no pre-existing Vault credential. This policy exists only for the case where a
# caller that already holds a Vault token (bootstrap job, operator shell, test
# harness) must be explicitly allowed to call the login endpoint with that token
# attached. It grants nothing else: no role management, no config access.

# Exchange a service account JWT for a Vault token. POST auth/kubernetes/login is
# a create-style request; both capabilities are listed because Vault checks
# create/update on the endpoint.
path "auth/kubernetes/login" {
  capabilities = ["create", "update"]
}
