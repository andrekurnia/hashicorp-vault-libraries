# runbooks — basic example: token-compromise tabletop on a dev server

A safe, local tabletop of the first half of
[`../../config/runbooks/token-compromise.md`](../../config/runbooks/token-compromise.md): stage a
disposable "compromised" token, revoke it **by accessor** with a short-lived incident-responder
token, then revoke leases by prefix. Everything runs against a **dev server (in-memory, local
development only)** on loopback with placeholder names (`<ROOT_TOKEN>`, `<ACCESSOR>`).

The dev server is not sealed during this exercise: `vault operator seal` exists, but a sealed dev
server cannot be unsealed (its unseal keys are never printed). The real seal/unseal procedure is in
[`../../config/runbooks/seal-unseal.md`](../../config/runbooks/seal-unseal.md).

## Prerequisites

- Vault CLI 1.16+ (`vault version`), `bash`, and `jq`.
- Nothing outside loopback is contacted. All tokens are disposable and stored only in `/tmp`
  files for the duration of the exercise.

## Steps

### 1. Start the dev server (terminal A)

```bash
vault server -dev \
  -dev-root-token-id="<ROOT_TOKEN>" \
  -dev-listen-address="127.0.0.1:8200"
```

**In-memory, local development only:** unsealed at start, no durable storage, everything vanishes
when the process exits.

### 2. Point the CLI at it and write the responder policy (terminal B)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault policy write incident-responder ../../policies/incident-responder.hcl
vault token create \
  -policy=incident-responder \
  -ttl=20m \
  -display-name=incident-responder \
  -field=token > /tmp/incident-responder-token
```

The responder token has a 20-minute TTL. Its policy grants token/lease revocation and status
reads; its only `sudo` grants are `auth/token/accessors` (list) and `sys/audit` (read), which Vault
requires to be root-protected.

### 3. Stage a "compromised" application token and capture its accessor only

```bash
vault token create \
  -policy=default \
  -ttl=30m \
  -display-name=compromised-app \
  -field=token > /tmp/compromised-token
COMPROMISED_ACCESSOR="$(vault token lookup -format=json "$(cat /tmp/compromised-token)" | jq -r '.data.accessor')"
echo "$COMPROMISED_ACCESSOR"
```

In a real incident the token value would be treated as already leaked; here the point is that all
subsequent triage works from the **accessor** alone. Do not echo `/tmp/compromised-token`.

### 4. Switch to the responder token and triage

```bash
export VAULT_TOKEN="$(cat /tmp/incident-responder-token)"

# Inspect the suspect token by accessor (no raw token value handled):
vault token lookup -accessor "$COMPROMISED_ACCESSOR"

# Enumerate token accessors (list + sudo on auth/token/accessors):
vault list auth/token/accessors

# Review outstanding token leases under the token-create prefix:
vault list sys/leases/lookup/auth/token/create/
```

`vault token lookup -accessor` prints metadata only: accessor, display name, policies, TTL, issue
and expiry times. Notice the responder token cannot read secrets or policies — try
`vault policy list` and expect `Code: 403`, which is the least-privilege boundary working.

### 5. Contain: revoke the compromised token by accessor

```bash
vault token revoke -accessor "$COMPROMISED_ACCESSOR"

# Confirm the accessor no longer resolves (expect an error such as "invalid accessor"):
vault token lookup -accessor "$COMPROMISED_ACCESSOR" || true
```

Revocation happens before full investigation — contain first, investigate after. The lookup now
fails, which is the expected outcome.

### 6. Contain: revoke leases by prefix

Token leases live under the `auth/token/create/` prefix. In a real incident you would normally
revoke a **narrower** prefix for the affected credential source (for example
`database/creds/<role-name>` or `aws/creds/<role-name>`). On a dev server there is no database or
cloud engine, so the tabletop uses the token-create prefix:

```bash
# One more disposable token so the prefix revoke has something to revoke:
export VAULT_TOKEN="<ROOT_TOKEN>"
vault token create -policy=default -ttl=30m -display-name=leaky-app -field=token > /tmp/leaky-token

export VAULT_TOKEN="$(cat /tmp/incident-responder-token)"
vault lease revoke -prefix "auth/token/create/"
```

Expect `Success! Revoked <N> lease(s)`. This revokes **every** token lease under that prefix —
including the incident-responder token's own lease — so the responder token stops working right
after the command. That is why the next step switches back to the root token. In a real incident,
narrow the prefix to the compromised client's credentials, and remember that revoking leases does
not replace rotating the underlying credential at the source.

If the count is 0, compare with the listing from step 4: the prefix matches the accessors shown
there.

### 7. Verify (read-only)

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) checks server state, the `incident-responder` policy,
outstanding leases, capability probes and token metadata. It never prints secret values and makes
no changes.

### 8. Clean up

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md) to remove the policy and temporary
files and to stop the dev server.

## What just happened

- **Triage works from accessors, not token values.** Listing accessors needs `sudo` on
  `auth/token/accessors`; revoking by accessor then never requires handling the raw token, which
  keeps it out of shell history and tickets.
- **Contain before investigating.** The token was revoked in step 5 before any deep analysis, and
  leases were revoked separately because revoking a token does not automatically revoke the
  leases it created.
- **The responder policy is deliberately powerless beyond containment.** It cannot read secrets,
  list policies or change mounts — `vault policy list` returning 403 is the policy working, not a
  fault.
- **Prefix revocation is sharp.** `auth/token/create/` covers every token with a lease, including
  the responder's own; production runbooks use narrow, credential-specific prefixes.
- **No sealing on dev.** `vault operator seal` exists in Vault 1.16+ and the seal/unseal procedure
  is documented for real clusters, but a dev server has no printable unseal keys, so the tabletop
  leaves sealing to [`../../config/runbooks/seal-unseal.md`](../../config/runbooks/seal-unseal.md).
- **The dev server is in-memory, local development only.** Stopping it discards all state, tokens
  and policies.

## Related

- [`../../README.md`](../../README.md) — runbook index, severity guide and first-five-minutes checklist.
- [`../../config/runbooks/token-compromise.md`](../../config/runbooks/token-compromise.md) — the full procedure this tabletop practises.
- [`../../config/runbooks/seal-unseal.md`](../../config/runbooks/seal-unseal.md) — seal and unseal for real clusters.
- [`../../policies/incident-responder.hcl`](../../policies/incident-responder.hcl) — the policy written above.
- [`../../verify.sh`](../../verify.sh) — read-only verification.
- [`../../rotate-revoke.md`](../../rotate-revoke.md) — rotation and revocation routine.
- [`../../../../use-cases/README.md`](../../../../use-cases/README.md) — scenario index.
