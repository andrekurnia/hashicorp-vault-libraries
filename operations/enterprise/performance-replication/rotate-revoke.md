# Performance replication — rotation and revocation (Vault Enterprise)

Templates for rotating the credentials performance replication uses, revoking trust between clusters, and removing example artefacts. Nothing here was executed against a live cluster. `VAULT_ADDR` decides which cluster a command targets. Every `sys/replication/*` endpoint is restricted: use a root token or the operator token bound to `policies/replication-operator.hcl` (with `sudo` on the exact path).

## 1. Rotate a secondary activation token

Activation tokens are single-use wrapping tokens with a TTL (default `30m`). Rotate by revoking the old registration and minting a fresh token.

```bash
# On the PRIMARY: stop accepting the old secondary registration
vault write sys/replication/performance/primary/revoke-secondary id="<SECONDARY_ID>"

# Mint a new short-TTL activation token for the same id
umask 077
vault write -format=json sys/replication/performance/primary/secondary-token \
  id="<SECONDARY_ID>" \
  ttl="30m" > perf-secondary-activation.wrap.json
chmod 600 perf-secondary-activation.wrap.json
rm -f perf-secondary-activation.wrap.json   # after the secondary consumes it
```

Re-pointing an existing secondary without a full re-enable uses `update-primary` (section 4). If you use `update-primary` with a new `token`, re-create the secondary's path filter afterwards under the new secondary cluster ID.

## 2. Rotate cluster bootstrap credentials

- **Root tokens:** generate a replacement root token, store it in the break-glass vault, then revoke the old one by accessor (`vault token revoke -accessor "<ACCESSOR>"`).
- **Unseal or recovery keys:** run a rekey ceremony per cluster (see [seal-wrap](../seal-wrap/rotate-revoke.md)).
- **Cluster TLS certificates:** rotate the listener certificates on each cluster, restart/reload Vault, then confirm `connection_status: "connected"` on the primary and `connection_state: "ready"` on each secondary.
- **Example operator tokens:** operator tokens created with `-ttl=1h -renewable=false` expire on their own; revoke early with `vault token revoke -accessor "<ACCESSOR>"`.

## 3. Delete or re-apply a path filter

Path filters are keyed by the secondary cluster ID (`secondary_id` from the secondary's status).

```bash
# On the PRIMARY: read the filter, then delete it to restore default replication
vault read "sys/replication/performance/primary/paths-filter/<SECONDARY_CLUSTER_ID>"
vault delete "sys/replication/performance/primary/paths-filter/<SECONDARY_CLUSTER_ID>"

# Re-apply a filter from the example payload (run from this topic folder)
vault write "sys/replication/performance/primary/paths-filter/<SECONDARY_CLUSTER_ID>" \
  @config/paths-filter.json
```

Deleting a path filter does not delete data; it stops restricting which mounts replicate to that secondary. After deleting a filter, expect mounts that were previously excluded to begin replicating.

## 4. Demote, disable, or re-point clusters

```bash
# On the PRIMARY: demote it before promoting any secondary
vault write -f sys/replication/performance/primary/demote

# On the PRIMARY: disable performance replication. Re-enabling later assigns a
# NEW cluster ID; every secondary must be re-initialized or re-pointed.
vault write -f sys/replication/performance/primary/disable

# On a SECONDARY: disable performance replication. Restricted endpoint (root or sudo).
vault write -f sys/replication/performance/secondary/disable

# On a SECONDARY: re-point at a new primary by cluster address (preferred for
# performance secondaries). update_primary_addrs and token are mutually exclusive.
vault write sys/replication/performance/secondary/update-primary \
  update_primary_addrs='["<NEW_PRIMARY_CLUSTER_ADDR>"]'

# Clear knowledge of a dead primary while staying a secondary:
vault write sys/replication/performance/secondary/update-primary token=""
```

## 5. Revoke tokens and leases

Tokens and leases are local to each performance cluster, so revoke them on each cluster that issued them.

```bash
# List token accessors (root/sudo on auth/token/accessors) and revoke one
vault list -format=json auth/token/accessors | jq -r '.data.keys[]' | head -n 5
vault token revoke -accessor "<ACCESSOR>"

# Revoke every lease under a mount prefix on this cluster
vault lease revoke -prefix database/

# Revoke an unused wrapping activation token
vault token revoke "<WRAPPING_TOKEN>"
```

## 6. Remove example resources

```bash
# On the PRIMARY: demo mounts and policies created by the walkthrough
vault secrets disable secret/
vault policy delete replication-operator
vault policy delete replication-readonly

# On the SECONDARY: the local-only demo mount and policies
vault secrets disable local-kv/
vault policy delete replication-operator
vault policy delete replication-readonly

# Local activation files
rm -f perf-secondary-activation.wrap.json
```

## 7. Verify removal

```bash
# Replication disabled (expect no mode field) on the cluster you disabled
vault read -format=json sys/replication/performance/status || echo "performance replication disabled on this cluster"

# Path filter gone (expect an empty body or 404-style error)
vault read "sys/replication/performance/primary/paths-filter/<SECONDARY_CLUSTER_ID>" || echo "path filter removed"

# Policies removed
vault policy list | grep -E '^(replication-operator|replication-readonly)$' || echo "policies removed"

# Read-only verification script from this folder
bash verify.sh || true
```

Also remove any stored activation tokens or batch credentials from CI variables, runbook stores, and shell history.
