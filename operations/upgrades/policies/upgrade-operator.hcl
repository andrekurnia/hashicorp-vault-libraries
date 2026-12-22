# Upgrade operator policy: read-only cluster state for pre/post-upgrade checks.
# Give this policy to a short-lived token used during an upgrade window:
#   vault token create -policy=upgrade-operator -ttl=1h -max-ttl=4h -display-name=upgrade-operator
# The token can observe health, seal state and the installed version history, and nothing else.
# It cannot change configuration, take snapshots, manage mounts or force a failover.

# Health endpoint: initialized/sealed/standby/version. Unauthenticated by default; read-only here
# so the upgrade token works uniformly. No sudo capability is required for sys/health.
path "sys/health" {
  capabilities = ["read"]
}

# Seal status: initialized, sealed, unseal progress, version and seal type. Use it after every
# restart to confirm the node is unsealed on the expected version. No sudo required.
path "sys/seal-status" {
  capabilities = ["read"]
}

# Version history: LIST /sys/version-history returns the installed versions in chronological
# order (API added in Vault 1.10.0, tracking added in 1.9.0). The endpoint uses the LIST method
# only. Read-only; no sudo required.
path "sys/version-history" {
  capabilities = ["list"]
}
