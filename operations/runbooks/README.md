# runbooks — incident response runbooks for Vault OSS

## What it is

A set of five runbooks for the incidents that actually happen to a self-managed **Vault OSS
1.16+** cluster, plus the least-privilege policy an incident responder needs and a safe
dev-server tabletop to practise them. Each runbook follows the same shape: **Triggers →
Diagnosis → Decision points → Mitigation → Verification → Communication and evidence**.

| Runbook | Use when |
| --- | --- |
| [`config/runbooks/seal-unseal.md`](config/runbooks/seal-unseal.md) | A node is sealed and should be serving; unseal fails after restart; auto-unseal cannot reach KMS |
| [`config/runbooks/node-loss.md`](config/runbooks/node-loss.md) | A Raft node is lost or permanently failed; peer removal; adding a replacement; quorum math |
| [`config/runbooks/storage-corruption.md`](config/runbooks/storage-corruption.md) | Storage corruption, data loss, or quorum loss; restoring a snapshot in place or into a new cluster |
| [`config/runbooks/lost-keys.md`](config/runbooks/lost-keys.md) | Lost or compromised unseal shares, recovery keys, or root token; `generate-root` and `rekey` |
| [`config/runbooks/token-compromise.md`](config/runbooks/token-compromise.md) | A token, secret ID or dynamic credential leaked; revoke by accessor, revoke leases by prefix, rotate upstream |

Supporting files:

- [`policies/incident-responder.hcl`](policies/incident-responder.hcl) — short-lived incident
  triage policy (token and lease revocation, status and audit listing; no secret reads).
- [`examples/basic/README.md`](examples/basic/README.md) — tabletop on a dev server
  (in-memory, local development only) for the token-compromise procedure.
- [`verify.sh`](verify.sh) — read-only verification of server state, policy and capability probes.
- [`rotate-revoke.md`](rotate-revoke.md) — standing down tokens, leases and the policy after an
  incident.

## When to use it / When NOT to use it

Use this folder when:

- an incident is open or suspected and you need a procedure with exact, version-checked commands;
- you are running an incident-response drill or tabletop;
- you are writing environment-specific procedures and want a reviewed starting point.

Do **not** use it when:

- you want a tutorial for installing Vault — start at
  [`../../vault-core/README.md`](../../vault-core/README.md);
- you are making a planned change (upgrade, migration, plugin rollout) — use
  [`../upgrades/README.md`](../upgrades/README.md) or the relevant topic folder;
- you need to design audit logging, auto-unseal or backup policy — use
  [`../audit/README.md`](../audit/README.md), [`../auto-unseal/README.md`](../auto-unseal/README.md)
  and [`../snapshot-restore/README.md`](../snapshot-restore/README.md);
- a runbook's decision point does not match your topology — stop, escalate, and adapt the
  procedure rather than improvising destructive commands.

## How it works

### Severity guide

| Severity | Definition | Examples |
| --- | --- | --- |
| **SEV1** | Vault is unavailable cluster-wide, quorum is lost, or root/unseal material is compromised | Sealed cluster with fewer than threshold shares; Raft quorum loss; root token leaked; storage corruption |
| **SEV2** | Degraded but still serving, or a non-root credential is compromised | One node sealed with quorum intact; permanently dead peer; compromised application token or dynamic credential; root token lost while the cluster is unsealed |
| **SEV3** | No user impact; hygiene or follow-up | Expired or already-revoked token found in a log; lost share with threshold comfortably met; scheduled drill |

### Common first five minutes

1. **Declare severity and open an incident channel.** Assign a commander and a scribe; the scribe
   records timestamps and every command run.
2. **Do not paste secrets.** Work with accessors, paths and policy names. Never put unseal keys,
   recovery keys, root tokens or secret values in chat, tickets or shell history.
3. **Read state before changing anything:**

   ```bash
   export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
   export VAULT_CACERT="<CA_BUNDLE_PATH>"
   vault status
   vault read sys/health
   vault operator raft list-peers
   ```

4. **Preserve audit logs before cleanup.** Copy the audit device files (or syslog export)
   covering the exposure window to offline storage.
5. **Issue a short-lived incident-responder token** (20 minutes or less) instead of using the root
   token for triage:

   ```bash
   vault policy write incident-responder ./policies/incident-responder.hcl
   vault token create \
     -policy=incident-responder \
     -ttl=20m \
     -display-name=incident-responder \
     -field=token > /tmp/incident-responder-token
   export VAULT_TOKEN="$(cat /tmp/incident-responder-token)"
   ```

   Creating a token for another policy needs an operator/root token, so do this step before
   switching `VAULT_TOKEN`.

6. **Contain first when credentials are compromised** — revoke tokens by accessor and leases by
   prefix (`token-compromise.md`) — but never destroy evidence.
7. **Pick the runbook from the table above** and follow its Diagnosis before any Mitigation step.
   For destructive steps (`remove-peer`, `snapshot restore`, wiping a Raft data directory), have a
   second person read the command back before it runs.

### Why the incident-responder policy looks like that

- `auth/token/accessors` and `sys/audit` are root-protected: Vault requires `sudo` in addition to
  the path capability, so the policy grants `sudo` on exactly those two paths and explains why in
  the comment directly above each block.
- Everything else is the minimum for triage: read cluster state, list leases, revoke tokens and
  leases. The policy cannot read secret data, create tokens, change policies or manage mounts.
- Revocation is by accessor wherever possible so raw token values never need to be handled.

## Prerequisites

- Vault CLI 1.16+ on the responder's workstation; `jq` for JSON output. Where the CLI is older
  than the server, expect some subcommands or flags to differ — check `-help` first.
- Network access to the active node's TLS listener, and the cluster CA bundle for
  `VAULT_CACERT`.
- A way to issue the incident-responder token during an incident (a break-glass root token or an
  operator token that can create it). If the root token is lost, start with
  [`config/runbooks/lost-keys.md`](config/runbooks/lost-keys.md).
- Out-of-band reachability to unseal-share holders (for `generate-root`, `rekey`, `unseal`) and to
  node logs (`journalctl -u vault`).
- Runbooks reviewed for your topology, and at least one tabletop completed
  ([`examples/basic/README.md`](examples/basic/README.md)).

## Step-by-step walkthrough

1. **Practise first.** Run [`examples/basic/README.md`](examples/basic/README.md): it starts a dev
   server (in-memory, local development only), writes `incident-responder`, stages a disposable
   "compromised" token, revokes it by accessor and revokes leases by prefix — without sealing the
   dev server or using any real credential.
2. **During a real incident**, follow this order:
   - classify with the severity guide and complete the first-five-minutes checklist;
   - open the runbook that matches the symptom in the table above;
   - run the **Diagnosis** commands and record their output (they print no secrets);
   - walk the **Decision points** table and choose a branch explicitly;
   - run **Mitigation**, with a second person reading back any destructive command;
   - run the runbook's **Verification** section and [`verify.sh`](verify.sh);
   - complete **Communication and evidence** in the incident ticket.
3. **Run the read-only verification** whenever you want a quick state check:

   ```bash
   export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
   export VAULT_TOKEN="<INCIDENT_RESPONDER_OR_OPERATOR_TOKEN>"
   bash verify.sh
   ```

4. **Stand down** using [`rotate-revoke.md`](rotate-revoke.md): revoke the responder token, confirm
   revoked tokens and leases no longer resolve, keep or retire the policy deliberately, and
   complete the post-incident rotations (root token, unseal shares, upstream credentials).

## Verification

`verify.sh` is read-only and prints `[OK]` / `[FAIL]` lines for:

- initialized and unsealed state, `sys/health` (including whether this node is the active one),
  seal type and share counts (`sys/seal-status`);
- `vault operator raft list-peers` (informational on a dev server, which has no Raft);
- audit device listing (informational when the token cannot list audit devices);
- the `incident-responder` policy being present;
- leases currently listed under `auth/token/create/` (informational);
- capability probes for the paths the runbooks use (`auth/token/accessors`,
  `auth/token/revoke-accessor`, `sys/leases/revoke-prefix/...`, `sys/audit`);
- current token metadata from `vault token lookup`.

During an incident, each runbook's own **Verification** section is the acceptance test (for
example: lookup by accessor fails after revocation; `sys/seal-status` shows `sealed=false`). Close
the incident only when the runbook verification, `verify.sh` and the evidence capture are all
complete.

## Rotation and revocation

Full commands are in [`rotate-revoke.md`](rotate-revoke.md). Summary:

- **Incident-responder token:** 20-minute TTL; revoke it by value or accessor at incident close,
  and rotate it mid-incident if it was shared wider than intended.
- **Revoked tokens and leases:** confirm with `vault token lookup -accessor "<ACCESSOR>"` (must
  fail) and `vault lease lookup "<LEASE_ID>"` (must fail). Revoking a token does not revoke leases
  it created — revoke those by prefix too.
- **Root token:** regenerate on demand with `vault operator generate-root`, revoke after use;
  never rotate it by editing storage or reinitializing.
- **Unseal shares / recovery keys:** `vault operator rekey` (and `rekey -target=recovery-key`);
  old shares are invalidated when the rekey completes. See [`../rekey/README.md`](../rekey/README.md)
  and [`config/runbooks/lost-keys.md`](config/runbooks/lost-keys.md).
- **Upstream credentials:** after revoking leases, rotate the underlying database password, cloud
  access key or certificate — a revoked lease does not undo a copied credential.
- **Policy:** `incident-responder` lives in version control; delete it from a cluster only when it
  is no longer part of your response plan.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `vault status` reports `Code: 503` or connection refused | Node is sealed, stopped, or `VAULT_ADDR` / CA is wrong | Follow `config/runbooks/seal-unseal.md`; confirm `VAULT_ADDR` and `VAULT_CACERT` |
| `vault read sys/health` returns standby 429 or 503 | `sys/health` answers 429 on a standby node and 503 on a sealed node | Point `VAULT_ADDR` at the active node or append `?standbyok=true` for a liveness check |
| `Code: 403` on `vault list auth/token/accessors` | The token lacks `list` + `sudo` on `auth/token/accessors` (root-protected endpoint) | Use the `incident-responder` policy or an operator token; confirm with `vault token capabilities auth/token/accessors` |
| `Code: 403` on `vault audit list` | The token lacks `read` + `sudo` on `sys/audit` | Same as above; listing audit devices is root-protected |
| `vault list sys/leases/lookup/<prefix>` returns nothing | No leases under that prefix, or prefix typo | Check the mount path with `vault secrets list`; token leases live under `auth/token/create/` |
| A token still works after revocation | A different accessor was revoked, or an automated job minted a new token | Re-check with `vault token lookup -accessor "<ACCESSOR>"`, revoke the right accessor, and rotate the issuing identity |
| `vault operator raft remove-peer` is refused | Typo in the node ID, the node is not a peer, or the cluster has lost quorum | Compare with `vault operator raft list-peers`; if quorum is lost go to `config/runbooks/storage-corruption.md` |
| `vault operator raft snapshot restore` returns immediately and data is not there yet | The command exits once the snapshot is validated and accepted, not when the restore finishes | Watch `journalctl -u vault -f` until the post-unseal setup completes and the vault is unsealed; do not resume traffic before that |
| `vault operator generate-root` cannot make progress | Fewer than threshold keys supplied, wrong nonce, or the pending operation was cancelled by a restart or a second `-init` | Restart the ceremony with `vault operator generate-root -init` and collect `t` shares |
| `vault operator unseal` says the key did not verify | Wrong share, or the same share submitted twice | Submit `t` distinct shares from different holders; Vault rejects duplicates |
| `vault status` shows `Sealed true` on a dev server | Someone ran `vault operator seal` (or the process was stopped) on an in-memory dev server, whose unseal keys were never printed | Discard it and run `vault server -dev` again — dev servers are local-only and hold nothing durable |

## Security notes

- **No secrets in runbooks or tickets.** Every file here uses placeholders (`<UNSEAL_KEY>`,
  `<ROOT_TOKEN>`, `<ACCESSOR>`, `<SNAPSHOT_FILE>`). Share values never go in chat, tickets, shell
  history or code; prefer interactive prompts (`vault operator unseal`, `vault operator rekey`).
- **Least privilege during incidents.** Use the short-lived `incident-responder` token for triage.
  Its only `sudo` grants are on `auth/token/accessors` and `sys/audit`, both required by Vault to
  be root-protected, and both documented in the policy comments.
- **Accessor over value.** Triage and revoke by accessor so raw token values never need to be
  handled; if a value is already exposed, treat the ticket, chat or log that contains it as a
  second incident and clean it up.
- **Preserve evidence before cleanup.** Audit logs and journals are the record of what a
  compromised credential did; copy them off-host before rotating or disabling anything.
- **Two-person rule for destructive actions.** `remove-peer`, `snapshot restore`, wiping a Raft
  data directory and revoking broad lease prefixes can cause data loss; read the command back and
  record who approved it.
- **Revocation is not rotation.** Revoking a lease stops Vault from renewing it; a credential that
  was already copied must be rotated at the source (database, cloud IAM, CA).
- **Practice safely.** Use `vault server -dev` (in-memory, local development only) for tabletops
  and never run these procedures against production for the first time during an incident.
- **Keep runbooks current.** Re-verify commands after Vault upgrades; CLI flags and subcommands
  change between releases.

## Related

- [config/runbooks/seal-unseal.md](config/runbooks/seal-unseal.md) — sealed nodes and unseal failures.
- [config/runbooks/node-loss.md](config/runbooks/node-loss.md) — lost Raft nodes and peer removal.
- [config/runbooks/storage-corruption.md](config/runbooks/storage-corruption.md) — snapshot restore paths.
- [config/runbooks/lost-keys.md](config/runbooks/lost-keys.md) — lost shares, recovery keys, root token.
- [config/runbooks/token-compromise.md](config/runbooks/token-compromise.md) — leaked tokens and credentials.
- [policies/incident-responder.hcl](policies/incident-responder.hcl) — incident triage policy.
- [examples/basic/README.md](examples/basic/README.md) — dev-server tabletop.
- [verify.sh](verify.sh) — read-only verification.
- [rotate-revoke.md](rotate-revoke.md) — standing down tokens, leases and the policy.
- [../audit/README.md](../audit/README.md) — audit devices and tamper-evident logging.
- [../rekey/README.md](../rekey/README.md) — unseal key and recovery key rotation, root token generation.
- [../raft-ha/README.md](../raft-ha/README.md) — Raft cluster layout and quorum.
- [../snapshot-restore/README.md](../snapshot-restore/README.md) — snapshots and restore drills.
- [../auto-unseal/README.md](../auto-unseal/README.md) — KMS auto-unseal and seal migration.
- [../hardening/README.md](../hardening/README.md) — hardened baseline configuration and unit.
- [../telemetry/README.md](../telemetry/README.md) — alerts that trigger these runbooks.
- [../quotas/README.md](../quotas/README.md) — rate limiting and lease quotas.
- [../upgrades/README.md](../upgrades/README.md) — planned upgrades.
- [../plugins/README.md](../plugins/README.md) — plugin operations.
- [../../vault-core/README.md](../../vault-core/README.md) — baseline layout.
- [../../use-cases/README.md](../../use-cases/README.md) — scenario index.
- [../../use-cases/heavy/H1.2-backup-restore-dr-drill.md](../../use-cases/heavy/H1.2-backup-restore-dr-drill.md) — restore drill walkthrough.
- [../../use-cases/heavy/H1.4-tamper-evident-audit-pipeline.md](../../use-cases/heavy/H1.4-tamper-evident-audit-pipeline.md) — audit evidence pipeline.
