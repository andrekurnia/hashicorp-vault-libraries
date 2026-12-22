# Health reader policy: read-only access to node health and seal status.
# Intended for load-balancer health probes, monitoring agents and on-call dashboards.
# sys/health and sys/seal-status are unauthenticated by default; this policy lets a
# monitoring token query them if a deployment ever restricts those endpoints, and it
# never exposes secret data or allows any state change.

# Node health: HTTP 200 active, 429 standby, 474 standby cannot reach active,
# 501 uninitialized, 503 sealed.
path "sys/health" {
  capabilities = ["read"]
}

# Seal status: initialized/sealed flags, unseal progress, seal type and version.
path "sys/seal-status" {
  capabilities = ["read"]
}
