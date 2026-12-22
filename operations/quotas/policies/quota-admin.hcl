# Quota administrator policy: manage Vault rate-limit quotas and the global quota config.
# Hand this policy only to operators (or an automation job) that own rate limiting; never to
# application tokens. Issue short-lived tokens:
#   vault token create -policy=quota-admin -ttl=15m -max-ttl=1h -display-name=quota-admin
# No secret paths, no token management and no mount administration are granted.

# Global quota configuration: read current settings and update the options
# (enable_rate_limit_audit_logging, enable_rate_limit_response_headers, exempt paths).
# Per the quota API docs this is an administrative (restricted) endpoint; the documented
# parameters do not require the sudo capability, so it is not granted here.
path "sys/quotas/config" {
  capabilities = ["read", "update"]
}

# List the names of existing rate-limit quota rules (names only, no rule bodies).
path "sys/quotas/rate-limit" {
  capabilities = ["list"]
}

# Create, read, update and delete individual rate-limit quota rules by name.
# Documented as an administrative endpoint; no sudo capability is required for
# sys/quotas/rate-limit/* per the quotas API docs, so it is intentionally omitted.
path "sys/quotas/rate-limit/*" {
  capabilities = ["create", "read", "update", "delete"]
}
