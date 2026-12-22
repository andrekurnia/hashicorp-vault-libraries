# Runbook: suspected token or credential compromise

Severity guide: **SEV1** if a root token, unseal share or KMS credential is involved, or if data
exfiltration is suspected; **SEV2** for a compromised application token or dynamic credential;
**SEV3** for a token that was already expired or revoked when discovered.

Work by **accessor**, not by raw token value: a token value in a ticket, chat or shell history is
itself a new exposure. Placeholders only: `<ACCESSOR>`, `<TOKEN_FILE>`, `<LEASE_ID>`,
`<MOUNT_PATH>`, `<ROLE_NAME>`, `<VAULT_ADDR>`.

## Triggers

- A token, secret ID or credential appears in a repository, log, CI output, screenshot or error
  message.
- An audit-log alert shows unusual token use (unexpected client address, privilege probe, bulk
  reads) — see [`../../../audit/README.md`](../../../audit/README.md).
- A leak is reported by a third party (vendor, researcher, customer).
- A host or CI runner that had a token file is suspected compromised.

## Diagnosis

Use a freshly issued, short-lived `incident-responder` token
([`../../policies/incident-responder.hcl`](../../policies/incident-responder.hcl)); it can revoke
tokens and leases but cannot read secret data. Do not use the root token for triage if the
incident-responder policy is available.

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
export VAULT_TOKEN="<INCIDENT_RESPONDER_TOKEN>"

# Identify the token from its accessor (never print the raw token):
vault token lookup -accessor "<ACCESSOR>"

# If the token value is in hand, look it up without echoing it, e.g. read from a file:
vault token lookup "$(cat <TOKEN_FILE>)"

# Enumerate accessors when the accessor is unknown:
vault list -format=json auth/token/accessors | jq -r '.[]'

# Confirm audit logging is intact:
vault audit list
```

Record from the lookup: `accessor`, `display_name`, `policies`, `ttl`, `issue_time`,
`expire_time`, `path` (the auth method that issued it) and whether it is orphaned/renewable.

Then size the blast radius:

```bash
# Leases issued under an auth or secrets mount, e.g. dynamic database/cloud credentials:
vault list sys/leases/lookup/<MOUNT_PATH>/creds/
vault list sys/leases/lookup/auth/token/create/
```

- Which policies did the token hold, and therefore which paths could it reach?
- Was it a root token? A token with `sudo` paths? A high-privilege batch token?
- Has it been used since the leak? Pull the matching audit-log entries (by accessor, time window,
  client address) from the audit device.

## Decision points

| Situation | Decision |
| --- | --- |
| Token is still valid | Revoke it now by accessor — contain first, investigate after. Do not wait for full triage |
| Dynamic credentials were leased to the token or the compromised client | Revoke leases by prefix, **then** rotate the underlying credential at the target system (database password, cloud access key) |
| Root token or a `sudo`-capable token is involved | Escalate to SEV1; revoke the token, then generate a new root token with `vault operator generate-root` if root access is needed, and rotate unseal shares with `vault operator rekey` if host compromise is suspected |
| Secret values were readable by the token | Treat those secrets as exposed: rotate them at source, then update Vault; preserve audit logs for forensics |
| AppRole / other auth-method credentials leaked (secret ID, password) | Revoke leases issued through that auth mount and rotate the auth method's credentials at the mount |

## Mitigation

### Revoke tokens

```bash
# Revoke the compromised token by accessor (the responder token's policy allows this):
vault token revoke -accessor "<ACCESSOR>"

# If you have the token value (and only then):
vault token revoke "<COMPROMISED_TOKEN>"
```

Revoking a token invalidates the token itself; leases it created can outlive it unless they are
revoked too, so continue with the next step.

### Revoke leases by prefix

```bash
# Example prefixes — use the mount and role the compromised client used:
vault lease revoke -prefix "<MOUNT_PATH>/creds/<ROLE_NAME>"
vault lease revoke -prefix "auth/token/create/"
```

- `vault lease revoke -prefix` revokes the whole tree under that prefix. Prefer a narrow prefix
  over a broad one: revoking a broad prefix may cut off healthy clients and, if it covers
  `auth/token/create/`, other tokens.
- After revoking Vault leases, rotate the underlying credential wherever it was issued: change
  the database user's password, disable/deactivate the cloud access key, remove the SSH
  certificate authority grant. A revoked lease does not undo a credential that has already been
  copied out.

### Root token or host compromise

```bash
# With the root token still available, revoke it once a replacement path is ready:
vault token revoke "<OLD_ROOT_TOKEN>"
# Generate a replacement when needed (needs t unseal shares or recovery keys):
vault operator generate-root -init
# Then rotate unseal material if the host was compromised:
vault operator rekey -key-shares=5 -key-threshold=3
```

Details for both ceremonies are in [`lost-keys.md`](lost-keys.md) and
[`../../../rekey/README.md`](../../../rekey/README.md).

### Clean up the source of the leak

Remove the token from wherever it leaked (repository history, CI variable, log file, image
layer). Rotate the CI job's identity so a new token is minted next run, and add a secret-scanning
rule or pre-commit check that would catch this class of leak.

## Verification

```bash
vault token lookup -accessor "<ACCESSOR>"          # must fail: accessor no longer resolves
vault token lookup -accessor "<ACCESSOR>"          # (repeat for every compromised accessor)
vault lease lookup "<LEASE_ID>"                    # must fail for revoked leases
vault list sys/leases/lookup/<MOUNT_PATH>/creds/   # revoked credentials gone
vault audit list                                   # audit devices still enabled
```

- The lookup errors confirm revocation; a failure here means the token is still live — revoke
  again and check you used the right accessor.
- Confirm no new leases or tokens appear under the compromised accessor or auth mount path in
  the audit logs after the revocation time.
- Confirm upstream rotation: the old database password / cloud key no longer authenticates.

## Communication and evidence

- **Preserve audit logs first.** Copy the audit device files (or syslog export) covering the
  exposure window to write-once/offline storage before any cleanup can rotate them. Export the
  relevant entries: timestamp, accessor, path, client address, operation.
- Record in the incident ticket: how the credential leaked, what it was, accessor IDs (never token
  values), the revocation commands and their timestamps, the upstream credentials rotated, and
  who was notified.
- Notify data owners if any secret the token could read is sensitive, and document whether it was
  accessed after the leak.
- Schedule a post-incident review: reduce TTLs, scope the policy tighter, add response wrapping
  or short-lived dynamic credentials for the affected workflow.
