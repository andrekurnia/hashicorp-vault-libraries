# runbooks — rotation and revocation

Standing down after an incident (or after a tabletop): revoke the incident-responder token,
confirm revoked material no longer resolves, keep or retire the policy deliberately, and hand the
post-incident rotations to their owning procedures.

Placeholders only (`<ACCESSOR>`, `<ROOT_TOKEN>`, `<INCIDENT_RESPONDER_TOKEN>`, `<LEASE_ID>`).
Export `VAULT_ADDR` and an operator/root token for administrative steps:

```bash
export VAULT_ADDR="https://<VAULT_ADDR_HOST>:8200"
export VAULT_CACERT="<CA_BUNDLE_PATH>"
export VAULT_TOKEN="<OPERATOR_OR_ROOT_TOKEN>"
```

Version assumption: Vault OSS 1.16+ (`vault operator seal`, `incident-responder` policy paths).

## 1. Rotate the incident-responder token

The responder token is short-lived (20 minutes). Rotate it mid-incident if it was shared wider
than intended, and always revoke it at incident close.

```bash
# Revoke by value when you have it:
vault token revoke "<INCIDENT_RESPONDER_TOKEN>"

# Or revoke by accessor when you only know the accessor
# (auth/token/accessors needs list + sudo, so use an operator/root token):
vault list -format=json auth/token/accessors | jq -r '.[]'
vault token revoke -accessor "<RESPONDER_ACCESSOR>"

# Issue a fresh short-lived responder token if triage continues:
vault token create \
  -policy=incident-responder \
  -ttl=20m \
  -display-name=incident-responder \
  -field=token > /tmp/incident-responder-token
```

Delete `/tmp/incident-responder-token` as soon as the incident is closed.

## 2. Confirm compromised tokens and leases are dead

```bash
# Must fail: the accessor no longer resolves.
vault token lookup -accessor "<COMPROMISED_ACCESSOR>"

# Must fail for revoked leases.
vault lease lookup "<LEASE_ID>"

# Revoked leases should be gone from the listing:
vault list sys/leases/lookup/<MOUNT_PATH>/creds/
```

If a lookup still succeeds, the wrong accessor or lease ID was revoked — revoke the right one and
check whether an automated job re-issued a token (rotate the issuing identity as well).

## 3. Hand over post-incident rotations

These are owned by their topic procedures; do not improvise them during stand-down:

- **Root token:** revoke the incident root token (`vault token revoke "<ROOT_TOKEN>"`) and
  generate a new one only when needed via `vault operator generate-root` — see
  [`../rekey/README.md`](../rekey/README.md) and
  [`config/runbooks/lost-keys.md`](config/runbooks/lost-keys.md).
- **Unseal shares / recovery keys:** if a share or host was compromised, run
  `vault operator rekey` (or `vault operator rekey -target=recovery-key`) so old shares stop
  working — see [`config/runbooks/lost-keys.md`](config/runbooks/lost-keys.md).
- **Upstream credentials:** rotate the database password, cloud access key or certificate behind
  every revoked lease at the source system. A revoked lease does not undo a credential that was
  already copied out.
- **Leaked source:** remove the credential from repository history, CI variables, logs or images,
  and rotate the CI job's identity so the next run mints a fresh token.

## 4. Retire or keep the policy

`incident-responder` is part of the response plan and lives in version control
([`policies/incident-responder.hcl`](policies/incident-responder.hcl)). Keep it on the cluster so
the next incident can issue a token without first writing a policy. Update it with
`vault policy write incident-responder ./policies/incident-responder.hcl` after any change.

Delete it only when it is no longer part of your plan (or in a throwaway dev environment):

```bash
vault policy delete incident-responder
vault policy list
```

## 5. Clean up the dev-server tabletop

If you ran [`examples/basic/README.md`](examples/basic/README.md), finish with the root token
before stopping the server:

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
vault token revoke "<INCIDENT_RESPONDER_TOKEN>"
vault policy delete incident-responder
rm -f /tmp/incident-responder-token /tmp/compromised-token /tmp/leaky-token
unset VAULT_TOKEN VAULT_ADDR
```

Then stop the dev server with `Ctrl+C`. The dev server is **in-memory, local development only** —
stopping it discards all state, so no further cleanup is needed.

## 6. Verify stand-down

```bash
export VAULT_TOKEN="<OPERATOR_OR_ROOT_TOKEN>"
bash verify.sh
vault token lookup -accessor "<RESPONDER_ACCESSOR>" || true   # must fail
```

- `verify.sh` reports `[OK]` for an initialized, unsealed server, the `sys/health` and
  `sys/seal-status` reads, and (where the token has the right capabilities) audit devices and
  leases. With the policy deleted in a dev environment, the policy check reports `[FAIL]` until
  you rewrite it — expected after step 5.
- The responder accessor lookup must fail.
- The incident ticket records: who revoked what and when, which upstream credentials were rotated,
  and where audit evidence was preserved.
