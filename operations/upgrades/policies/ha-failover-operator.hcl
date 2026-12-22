# HA failover (step-down) policy: force the active node to step down for a planned failover.
# This is deliberately NOT part of the upgrade-operator policy:
#   * Vault's HA upgrade guide says NOT to issue a step-down at any time during a manual upgrade;
#     the active node is shut down gracefully (SIGINT/SIGTERM) and a standby takes over.
#   * Step-down is for planned maintenance outside the upgrade window (draining a host, moving
#     leadership on purpose). It can leave the cluster with no active node for a short period.
# Issue it only for the duration of the failover and revoke it afterwards:
#   vault token create -policy=ha-failover-operator -ttl=10m -max-ttl=30m -display-name=ha-failover

# Force the active node to step down (vault operator step-down, POST /v1/sys/step-down).
# sudo is required here because Vault's step-down CLI documentation specifies that the caller
# must hold update and sudo on sys/step-down.
path "sys/step-down" {
  capabilities = ["update", "sudo"]
}
