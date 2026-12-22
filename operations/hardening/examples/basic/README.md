# hardening — basic example: run the read-only posture checklist against a dev server

This walkthrough exercises [`../../config/check-posture.sh`](../../config/check-posture.sh) and
[`../../policies/hardening-auditor.hcl`](../../policies/hardening-auditor.hcl) against a **dev
server (in-memory, local development only)**. A dev server is deliberately *not* hardened, so
several `[FAIL]` lines are expected — the exercise is to see which controls are API-visible, make
the audit-device control pass by enabling two devices, and leave with a clean read-only report.

Every name, path and token below is a placeholder (`<ROOT_TOKEN>`, `<AUDITOR_TOKEN>`).

## Prerequisites

- Vault CLI 1.15+ and `bash`; the checklist script lives in the repository at
  `config/check-posture.sh`.
- Nothing outside loopback is contacted; the dev server keeps all state in memory.

## Steps

### 1. Start the dev server (terminal A)

```bash
vault server -dev \
  -dev-root-token-id="<ROOT_TOKEN>" \
  -dev-listen-address="127.0.0.1:8200"
```

The dev server is **in-memory, local development only**: unsealed at start, plain http on
loopback, no audit devices, no TLS. Do not treat its posture as a template for anything real.

### 2. Point the CLI at it (terminal B)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status
```

### 3. Write the auditor policy and issue a short-lived auditor token

```bash
vault policy write hardening-auditor ../../policies/hardening-auditor.hcl
vault token create \
  -policy=hardening-auditor \
  -ttl=20m \
  -display-name=hardening-auditor \
  -field=token > /tmp/hardening-auditor-token
```

The policy is read-only apart from `sudo` on `sys/audit`, which Vault requires to list audit
devices. Confirm that with the root token:

```bash
vault token capabilities sys/audit
```

### 4. Run the posture checklist as the auditor (first pass)

```bash
export VAULT_TOKEN="$(cat /tmp/hardening-auditor-token)"
bash ../../config/check-posture.sh
```

Expected shape on a fresh dev server (the script exits non-zero while findings remain):

- `[FAIL]` section 1 — `VAULT_ADDR is plain http on loopback (acceptable only for a local dev
  server, never for a real cluster)`.
- `[OK]` section 2 — initialized and unsealed, seal type `shamir` with its share counts printed.
- `[FAIL]` section 3 — `no audit devices enabled`.
- `[OK]` section 4 — auth method list readable, `userpass/` not enabled.
- `[OK]` section 5 — secrets engine list printed with the `Default TTL` and `Max TTL` columns
  (`system` on dev mounts, which a real deployment replaces with numeric TTLs via
  `vault secrets tune`).
- `(info: current token cannot list/read policies ...)` in section 6 — the auditor policy
  intentionally has no `sys/policies/acl` access.
- `[OK]` section 7 — current token is not a root token; display name, policies and TTL printed.
- Section 8 — reminder list of host-side controls that cannot be checked over the API.

### 5. Enable two audit devices (with the root token) and re-run

A single audit device is a single point of failure; the checklist requires two. On the dev server
both can be file devices under `/tmp` (dev-only paths):

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
vault audit enable file file_path=/tmp/vault-dev-audit-1.log
vault audit enable -path=file2 file file_path=/tmp/vault-dev-audit-2.log
vault audit list

export VAULT_TOKEN="$(cat /tmp/hardening-auditor-token)"
bash ../../config/check-posture.sh
```

Section 3 now prints `[OK] audit devices enabled: 2` and lists `file/` and `file2/`. The loopback
http finding in section 1 remains — that is correct for a dev server.

### 6. Look at what the auditor cannot do (least privilege in action)

```bash
vault audit disable file2/
vault policy list
```

Both calls fail with `Code: 403` / `permission denied`: disabling an audit device is a write, and
the auditor policy grants no writes and no policy access. That boundary is the point of the
policy.

### 7. Verify the repository state (read-only)

Switch back to the root token for the fullest output and run the topic verification script:

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) checks server state, transport, the `hardening-auditor`
policy, audit devices, auth methods, mounts and capability probes, and never prints secret
values.

### 8. Clean up

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md): revoke the auditor token, delete the
`hardening-auditor` policy, disable the dev audit devices, remove the temporary files and stop the
dev server.

## What just happened

- **API-visible controls are scriptable.** Initialization/seal state, audit devices, auth methods,
  mounts and token hygiene all come from read-only endpoints; the checklist turns them into
  `[OK]` / `[FAIL]` lines.
- **`sys/audit` read needs `sudo`.** Vault marks listing audit devices as root-protected, so the
  policy grants `read` + `sudo` on that one path and explains why in the comment directly above
  the block. Nothing else in the policy can write.
- **A dev server is not hardened.** Plain-http loopback, zero audit devices and `system` TTLs are
  expected findings; the checklist is meant to be run against real deployments with `https://`
  and numeric TTLs.
- **Two audit devices of different types** is the production target; the dev exercise uses two
  file devices only because a dev server has no syslog guarantee.
- **Findings stay read-only.** The auditor token can neither silence an audit device nor edit a
  policy; remediation always needs a separate operator or root token, and that separation is
  deliberate.

## Related

- [`../../README.md`](../../README.md) — hardening baseline, control table and troubleshooting.
- [`../../config/vault-hardened.hcl`](../../config/vault-hardened.hcl) — hardened server configuration.
- [`../../config/vault.service`](../../config/vault.service) — hardened systemd unit.
- [`../../config/check-posture.sh`](../../config/check-posture.sh) — the checklist run above.
- [`../../policies/hardening-auditor.hcl`](../../policies/hardening-auditor.hcl) — the policy written above.
- [`../../verify.sh`](../../verify.sh) — read-only verification.
- [`../../rotate-revoke.md`](../../rotate-revoke.md) — rotation and revocation routine.
- [`../../../../use-cases/README.md`](../../../../use-cases/README.md) — scenario index.
