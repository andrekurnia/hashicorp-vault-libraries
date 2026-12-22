# DR replication — rotation and revocation (Vault Enterprise)

This page covers rotating the credentials and tokens DR replication uses, revoking replication trust, and removing the example artefacts. Every command is a template with placeholders; nothing here was executed against a live cluster. All `sys/replication/*` endpoints are restricted endpoints: use a root token or the operator token bound to `policies/replication-operator.hcl` (which carries `sudo` on the exact paths).

Remember which cluster you are talking to. `VAULT_ADDR` decides whether a command runs on the primary or the secondary. `sys/replication/dr/secondary/*` commands that promote, disable, or update a primary require a `dr_operation_token` (see `examples/basic/README.md`, Step 8).

## 1. Rotate a replication activation token

Activation tokens are single-use wrapping tokens with a TTL (default `30m`). You cannot "renew" one; you revoke the old secondary registration and mint a fresh token.

```bash
# On the PRIMARY: invalidate the old activation for that secondary id
vault write sys/replication/dr/primary/revoke-secondary id="<SECONDARY_ID>"

# Mint a new short-TTL activation token for the same secondary id
umask 077
vault write -format=json sys/replication/dr/primary/secondary-token \
  id="<SECONDARY_ID>" \
  ttl="30m" > dr-secondary-activation.wrap.json
chmod 600 dr-secondary-activation.wrap.json

# Deliver out of band, then delete the file after the secondary consumes it
rm -f dr-secondary-activation.wrap.json
```

If the secondary is already enabled and you only want to re-point it to a new primary activation, use `sys/replication/dr/secondary/update-primary` with the DR operation token and the new `token` (or `update_primary_addrs`). Revoking and regenerating a token does not require disabling the secondary first, but update-primary does.

## 2. Rotate or delete a DR operation token

DR operation tokens have **no TTL**. Delete them as soon as the drill or failover finishes.

```bash
# On the SECONDARY. Vault 2.0.0+ also needs a valid Vault token it accepts.
vault write sys/replication/dr/secondary/operation-token/delete \
  dr_operation_token="<DR_OPERATION_TOKEN>"
unset DR_OPERATION_TOKEN
```

To rotate a pre-staged failover batch token (Vault 2.0.0+), create a new batch token on the primary with `policies/dr-operation-token-generator.hcl`, replace the stored copy in your runbook vault, and let the old batch token expire (batch tokens cannot be revoked). Keep the TTL long enough to cover the failover window and short enough to limit exposure.

```bash
# On the PRIMARY: issue a replacement failover credential with an explicit TTL
vault token create \
  -type=batch \
  -policy=dr-operation-token-generator \
  -ttl=720h \
  -display-name=dr-failover-batch
```

## 3. Rotate the underlying bootstrap credentials

DR replicates tokens and leases, so rotating cluster credentials is a normal Vault operation, not a replication-specific one:

- **Primary root token:** generate a new root token, update the break-glass store, revoke the old one (`vault token revoke -accessor "<ACCESSOR>"`). The change replicates to DR secondaries.
- **Unseal or recovery keys:** run a rekey ceremony on the primary (see [seal-wrap](../seal-wrap/rotate-revoke.md) and `../seal-wrap/config/rekey-ceremony-checklist.md`). Existing DR operation tokens remain valid until deleted, so delete them before rotating keys.
- **TLS certificates for `api_addr` and `cluster_addr`:** rotate on both clusters, then confirm `connection_status: "connected"` on the primary and `connection_state: "ready"` on the secondary afterwards.

## 4. Demote or disable replication

Choose exactly one of these per cluster and confirm which cluster should keep serving traffic first.

```bash
# On the PRIMARY: demote it to a DR secondary. It keeps its cluster ID and data,
# does not attempt to contact a primary, and can be reconnected to the same
# replication set with update-primary without wiping local storage.
vault write -f sys/replication/dr/primary/demote

# On the PRIMARY: disable DR replication entirely. Re-enabling later assigns
# a NEW cluster ID and invalidates every existing secondary registration.
vault write -f sys/replication/dr/primary/disable

# On the SECONDARY: disable DR replication. Requires the DR operation token.
vault write sys/replication/dr/secondary/disable dr_operation_token="<DR_OPERATION_TOKEN>"
```

Do not run `disable` on both sides while both are serving traffic. Never leave two primaries active: if a promotion happened, demote or shut down the old primary before anything else.

## 5. Revoke tokens and leases

If you are decommissioning a cluster or rotating credentials after a failover:

```bash
# List token accessors (root/sudo on auth/token/accessors) and revoke by accessor
vault list -format=json auth/token/accessors | jq -r '.data.keys[]' | head -n 5
vault token revoke -accessor "<ACCESSOR>"

# Revoke every lease under a mount prefix (example: a dynamic database mount)
vault lease revoke -prefix database/

# Revoke a wrapping token that was issued but never used
vault token revoke "<WRAPPING_TOKEN>"
```

`vault unwrap` is a write operation and consumes the wrapping token; reset a stale wrapping token by revoking it instead, as shown above.

## 6. Remove example policies and artefacts

```bash
# On each cluster where the example policies were written
vault policy delete replication-operator
vault policy delete replication-readonly
vault policy delete dr-operation-token-generator

# Local files that held wrapped activation tokens
rm -f dr-secondary-activation.wrap.json
```

## 7. Verify removal

```bash
# Policy removal
vault policy list | grep -E '^(replication-operator|replication-readonly|dr-operation-token-generator)$' || echo "policies removed"

# Replication state on each cluster (expect no mode field after disable)
vault read -format=json sys/replication/dr/status || echo "DR replication disabled on this cluster"

# Read-only verification script from this folder
bash verify.sh || true
```

After disabling the secondary, confirm the old primary no longer lists it under `known_secondaries` and that no stale `dr_operation_token` remains in shell history, CI variables, or runbook storage.
