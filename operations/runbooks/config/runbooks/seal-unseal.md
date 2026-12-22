# Runbook: sealed Vault node (unseal failure)

Severity guide: **SEV1** if the cluster has lost quorum or no node is serving requests;
**SEV2** if one node is sealed while the cluster still has quorum; **SEV3** for a planned restart
of a non-critical node.

All values are placeholders (`<VAULT_ADDR>`, `<UNSEAL_KEY>`, `<NODE_HOSTNAME>`). Never paste
unseal keys, recovery keys or root tokens into tickets, chat or terminal history — use the
interactive `vault operator unseal` prompt where possible.

## Triggers

- `vault status` reports `Sealed true` on a node that should be serving.
- Clients receive HTTP 503 with a message that Vault is sealed.
- Alert on `vault.core.unsealed == 0` (see [`../../../telemetry/README.md`](../../../telemetry/README.md)).
- A Shamir-sealed node restarted or rebooted (expected until unsealed).
- An auto-unseal node fails to unseal after a restart (KMS/HSM unreachable, credentials expired or
  key permissions changed).

## Diagnosis

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
vault status
vault read sys/seal-status
vault read sys/health
```

Record from `sys/seal-status`: `type` (for example `shamir`, or the configured KMS seal type),
`n` (key shares), `t` (threshold), `progress` (shares submitted so far) and `sealed`.

On the affected node:

```bash
journalctl -u vault -n 100 --no-pager
```

Look for the unseal error class:

- **Shamir node:** `progress` between 1 and `t-1` means a previous unseal attempt was started and
  abandoned; submit the remaining shares (distinct shares only — Vault rejects duplicates).
- **Auto-unseal node:** errors naming the KMS service (access denied, credential/role failure,
  network timeout, disabled key). Fix access with the same identity Vault uses; recovery keys do
  **not** unseal an auto-unseal node — they are for root-token generation, recovery-key rekey and
  `vault operator unseal -migrate` during seal migration.
- **Quorum impact:** a sealed Raft node does not vote. If enough nodes are sealed that the cluster
  has lost quorum, unsealing a quorum of nodes is the recovery.

## Decision points

| Situation | Decision |
| --- | --- |
| Shamir node, at least `t` holders reachable | Unseal now with `<t>` distinct shares |
| Shamir node, fewer than `t` shares reachable | Escalate to [`lost-keys.md`](lost-keys.md); do not reinitialize this cluster |
| Auto-unseal, KMS error | Fix KMS permissions/connectivity, then restart the service if the automatic unseal retry does not succeed |
| Seal type changed or unknown | Stop and escalate — do not experiment with unseal or seal-migration commands during an incident |
| Dev server (`vault server -dev`) is sealed | Its unseal keys were never printed; discard and restart it. Dev servers are in-memory, local development only |

## Mitigation

### Shamir-sealed node

Each holder runs the interactive command and enters their own share (preferred: the key is not
stored in shell history):

```bash
vault operator unseal
# prompt: "Unseal Key (will be hidden):"  -> holder enters <UNSEAL_KEY>
```

After `t` distinct shares Vault transitions to unsealed and resets `progress` to 0. Shares must
come from different holders; do not collect or transmit shares through shared channels.

### Auto-unseal node

1. Confirm the KMS configuration in `/etc/vault/vault.hcl` (`seal` stanza) is unchanged.
2. Verify the node's cloud identity / service account can reach the KMS key (network, IAM policy,
   key state not disabled or scheduled for deletion).
3. Watch the logs after access is restored; Vault retries auto-unseal automatically. If it does
   not recover within a few minutes, restart the service:

   ```bash
   sudo systemctl restart vault
   journalctl -u vault -f
   ```

   Wait for the log line indicating the vault is unsealed before sending traffic.

## Verification

```bash
vault status                                   # Sealed false, HA Mode active or standby
vault read sys/health                          # sealed=false, standby as expected
vault operator raft list-peers                 # on Raft clusters: expected voters, one leader
```

- Metrics: `vault.core.unsealed == 1` on the recovered node.
- Functional check with a scoped, short-lived token (never the root token): read one non-sensitive
  path or call `vault token lookup-self`.
- Confirm no node in the cluster is still sealed.

## Communication and evidence

- Timeline: first alert, `vault status` output (no secrets), commands run, time unsealed.
- Record which holder supplied which share number only (never the share value).
- Preserve the journal slice and any audit-log lines around the failure; open a follow-up to
  confirm whether the restart was expected (patching) or unexpected (host failure, OOM).
- For an auto-unseal failure, record the KMS error message and the fix applied so IAM drift can be
  corrected in configuration management.
