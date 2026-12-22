# Seal status reader policy: read-only view of seal state, health and leader for monitoring.
# Intended for a monitoring token with a short TTL (for example -ttl=1h -max-ttl=24h).
# sys/health, sys/seal-status and sys/leader are unauthenticated by default; this policy lets
# a monitoring token query them deliberately and grants nothing else.

# Seal status: initialized/sealed flags, seal type (awskms, azurekeyvault, gcpckms), recovery
# share metadata and migration flag.
path "sys/seal-status" {
  capabilities = ["read"]
}

# Node health: 200 active, 429 standby, 474 standby cannot reach active, 503 sealed.
path "sys/health" {
  capabilities = ["read"]
}

# Leader and HA information: ha_enabled, is_self and the current leader addresses.
path "sys/leader" {
  capabilities = ["read"]
}
