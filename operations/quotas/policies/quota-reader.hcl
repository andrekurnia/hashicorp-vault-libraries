# Quota reader policy: read-only visibility into rate-limit quotas and quota configuration.
# For dashboards, change review or on-call engineers who need to see limits without being able
# to change them. Issue short-lived tokens:
#   vault token create -policy=quota-reader -ttl=10m -max-ttl=1h -display-name=quota-reader

# Read the global quota configuration (audit logging flag, response header flag, exempt paths).
path "sys/quotas/config" {
  capabilities = ["read"]
}

# List the names of configured rate-limit quota rules.
path "sys/quotas/rate-limit" {
  capabilities = ["list"]
}

# Read an individual rate-limit quota rule by name (rate, interval, block_interval, path, role).
# No create/update/delete: this policy cannot change or remove limits.
path "sys/quotas/rate-limit/*" {
  capabilities = ["read"]
}
