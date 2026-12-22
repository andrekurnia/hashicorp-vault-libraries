# PKI — internal certificate authority: root, intermediate, roles, CRL, OCSP, ACME

`secrets/pki/` covers Vault's PKI secrets engine used as an **internal certificate authority**:
a root CA (kept offline or rarely touched) that signs an intermediate CA, the intermediate that
actually issues short-lived leaf certificates through named roles, CSR signing, revocation with
CRL/OCSP distribution, and the built-in ACME server.

- **Edition:** Vault Community Edition (OSS). No Enterprise features are required.
- **Minimum Vault version:** 1.15+ for the full command set. ACME (`config/acme`) needs 1.14+;
  `config/auto-tidy` needs 1.15+ (verify with `vault read pki_int/config/auto-tidy`);
  CRL `auto_rebuild` needs 1.12+; `vault write -field=...` and `-format=json` are older.
- **Policies:** [`policies/`](policies/) · **Walkthrough:** [`examples/basic/README.md`](examples/basic/README.md)
- **Config payloads:** [`config/`](config/) · **Verify:** [`verify.sh`](verify.sh) · **Rotate/revoke:** [`rotate-revoke.md`](rotate-revoke.md)

## What it is

The PKI engine is a CA plus an issuance API. Each mount (`pki/`, `pki_int/`, ...) holds one or
more **issuers** (a root, an intermediate, or an imported CA) and a set of **roles** that pin
down what may be issued: allowed domains, subdomains rule, TTL bounds, key type, SAN flags.
Clients call `issue/<role>` (Vault generates the key and returns cert + key + chain) or
`sign/<role>` (the client generated the key and sends a CSR). Every issued certificate gets a
serial number; revoking it updates the CRL and the OCSP responder of the mount that issued it.

Two mounts are used here, matching the classic split:

| Mount | Role | Typical TTL | What it holds |
|---|---|---|---|
| `pki/` | root CA (`root-2026`), kept administrative | `ttl=87600h` (10y), `max-lease-ttl=87600h` | Root certificate, signs only the intermediate |
| `pki_int/` | intermediate CA (`int-2026`), online issuer | `ttl=43800h` (5y), `max-lease-ttl=43800h` | Intermediate cert + key, roles, issued leaf certs, CRL |

Leaf certificate TTL is set per role: `ttl="24h"` default and `max_ttl="720h"` (30 days) in
[`config/role-web.json`](config/role-web.json). Short leaves are the point of PKI as a service:
renewal is automated, and revocation is cheap.

## When to use it / When NOT to use it

**Use PKI for**

- Internal TLS: mTLS service-to-service, internal HTTPS endpoints, database client certs.
- Workload identity with short-lived certificates (24h or less) issued at startup or on renewal.
- Any private-key material that should never be written by a human: Vault generates the key,
  returns the certificate and key once, and forgets the key (`no_store=false` stores the cert,
  never the private key).
- ACME clients inside your network (`vault` as an ACME directory, Vault 1.14+).

**Do NOT use PKI for**

- **Public-facing TLS** that browsers and external clients must trust — use a public CA or
  ACME against a public CA; a private root is not in public trust stores.
- **SSH host/user keys** — use the SSH secrets engine (`secrets/ssh/` in the full library).
- **Encryption keys** for application data — use [`secrets/transit/`](../transit/README.md).
- **Long-lived certificates for humans** or certificates you cannot renew automatically; prefer
  OIDC/SSO sessions. A leaf that outlives its role's rotation plan defeats the purpose.
- **Storing arbitrary certificates or keys** — that is KV's job (with all caveats in
  [`secrets/kv/`](../kv/README.md)).

## How it works

```
        root mount: pki/                         intermediate mount: pki_int/
   root/generate/internal  (ttl 87600h)      intermediate/generate/internal (ttl 43800h)
   issuer root-2026  ──signs──►              root/sign-intermediate  ─► intermediate/set-signed
                                                       │
                                          role "web": allowed_domains=["example.com"],
                                          allow_subdomains=true, ttl=24h, max_ttl=720h
                                                       │
                        app/agent ──► POST pki_int/issue/web  ──► cert + private key + chain (lease)
                        app/agent ──► POST pki_int/sign/web   ──► cert from a client CSR
                                                       │
                        revoke ──► POST pki_int/revoke {serial_number} ──► CRL rebuilt / OCSP answers
```

**Issuers and references.** Every CA in a mount is an issuer with an `issuer_ref` (an id, a
name like `root-2026`/`int-2026`, or the keyword `default`). Paths without an issuer segment
(`pki_int/issue/web`, `pki_int/revoke`, `pki_int/cert/crl`) act on the mount's **default**
issuer. `vault list pki_int/issuers` and `vault read pki_int/issuer/default` inspect it.

| Operation | Endpoint (mount `pki_int`) | Notes |
|---|---|---|
| Create root CA | `POST pki/root/generate/internal` | `common_name`, `ttl`, `key_type`, `key_bits`, `issuer_name` |
| Create intermediate CSR | `POST pki_int/intermediate/generate/internal` | returns `csr` (`-field=csr`) |
| Sign intermediate CSR | `POST pki/root/sign-intermediate` | `csr`, `format=pem_bundle`, `ttl` |
| Install signed intermediate | `POST pki_int/intermediate/set-signed` | `certificate=@file` |
| AIA / CRL URLs | `POST pki/config/urls` | `issuing_certificates`, `crl_distribution_points`, `ocsp_servers`, `enable_templating` |
| Create/update role | `POST pki_int/roles/<name>` | see [`config/role-web.json`](config/role-web.json) |
| Issue (Vault-held key) | `POST pki_int/issue/<role>` | returns `certificate`, `private_key`, `ca_chain`, `serial_number`, lease |
| Sign CSR | `POST pki_int/sign/<role>` | client keeps the private key; same role constraints |
| Revoke | `POST pki_int/revoke` | `serial_number` (or `certificate`), optional `revocation_reason` |
| CRL | `GET pki_int/cert/crl` (JSON), `pki_int/crl`, `pki_int/crl/pem` | `GET pki_int/crl/rotate` forces a rebuild |
| CA certificate | `GET pki_int/cert/ca` (JSON), `pki_int/cert/ca_chain` (PEM chain) | also `pki_int/issuer/<ref>/json` or `/pem` |
| List issuers | `LIST pki_int/issuers` | returns issuer ids |
| Set default issuer | `POST pki_int/config/issuers` | `default=<issuer_ref>` (or `GET` to read it) |
| List stored certificates | `LIST pki_int/certs` | serial numbers only; `no_store=false` certs |
| OCSP responder | `POST pki_int/ocsp` (DER) | settings live in `pki_int/config/crl`: `ocsp_disable`, `ocsp_expiry` |
| Tidy | `POST pki_int/tidy`, status at `GET pki_int/tidy-status` | `tidy_cert_store=true`, `tidy_revoked_certs=true`; schedule via `pki_int/config/auto-tidy` (1.15+) |
| ACME directory | `GET /v1/pki_int/acme/directory` | configured via `pki_int/config/acme`, `pki_int/config/cluster` (1.14+) |

**Roles are the security boundary.** A role fixes `allowed_domains`, `allow_subdomains`,
`allow_bare_domains`, `allow_glob_domains`, `allow_wildcard_certificates`, `allow_any_name`,
`enforce_hostnames`, `allow_ip_sans`, `key_type`/`key_bits`, `server_flag`/`client_flag`,
`require_cn`, `no_store`, `not_before_duration`. Keep `allow_any_name=false` and
`allow_wildcard_certificates=false` unless you truly need them: a role that can issue any name
is a role that can impersonate any internal service.

**Leases and TTLs.** An issued certificate is a lease: `vault lease renew` re-issues with a new
validity up to the role's `max_ttl`, `vault lease revoke` revokes the certificate. The same
certificate is also revocable by serial after its lease is gone. Root/intermediate generation
and signing do not issue renewable leases — those are administrative, long-lived objects.

**Why an intermediate.** The root key stays offline (`pki/` is not used for day-to-day
issuance, and can be disabled or exported to offline storage after signing the intermediate).
If the intermediate key is compromised you can issue a new intermediate, keep the same root,
and only lose the trust of the intermediate's CRL. Rotating a root requires distributing a new
root to all trust stores, which is far more expensive.

## Prerequisites

- Vault OSS 1.15+ (`vault version`) on `PATH`; `openssl` (for the CSR example in
  [`config/enroll-openssl.sh`](config/enroll-openssl.sh)) and `jq` optional.
- A lab server: `vault server -dev -dev-listen-address="127.0.0.1:8200"` — **in-memory, local
  development only**. Everything (CA keys, certs, policies) vanishes when the process exits.
- Shell variables (placeholders only):

```bash
export VAULT_ADDR="<VAULT_ADDR>"     # e.g. http://127.0.0.1:8200 for the local dev server only
export VAULT_TOKEN="<TOKEN>"         # dev root token for a throwaway server; never commit a real token
```

- For real use: a resolvable hostname or IP for Vault in the AIA/CRL URLs (`pki/config/urls`)
  and a plan for distributing the root CA certificate to trust stores (OS, Java, Go, browsers,
  Kubernetes ConfigMaps, ...).

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). Summary
(all TTLs explicit):

```bash
# 1. Root CA mount: 10-year root, kept administrative.
vault secrets enable -path=pki pki
vault secrets tune -max-lease-ttl=87600h pki
vault write -field=certificate pki/root/generate/internal \
  common_name="<ORG> Root CA" issuer_name="root-2026" ttl=87600h key_type=rsa key_bits=4096 > root_ca.pem
vault write pki/config/urls \
  issuing_certificates="$VAULT_ADDR/v1/pki/ca" crl_distribution_points="$VAULT_ADDR/v1/pki/crl"

# 2. Intermediate mount: 5-year intermediate, the only mount that issues leaves.
vault secrets enable -path=pki_int pki
vault secrets tune -max-lease-ttl=43800h pki_int
vault write -field=csr pki_int/intermediate/generate/internal \
  common_name="<ORG> Intermediate Authority" issuer_name="int-2026" ttl=43800h > pki_int.csr
vault write -field=certificate pki/root/sign-intermediate \
  csr=@pki_int.csr format=pem_bundle ttl=43800h > pki_int.crt
vault write pki_int/intermediate/set-signed certificate=@pki_int.crt
vault write pki_int/config/urls \
  issuing_certificates="$VAULT_ADDR/v1/pki_int/ca" crl_distribution_points="$VAULT_ADDR/v1/pki_int/crl" \
  ocsp_servers="$VAULT_ADDR/v1/pki_int/ocsp"

# 3. Issuing role: 24h default, 30d max, only *.example.com.
vault write pki_int/roles/web \
  allowed_domains="example.com" allow_subdomains=true allow_bare_domains=false \
  enforce_hostnames=true allow_ip_sans=false allow_wildcard_certificates=false \
  key_type="ec" key_bits=256 ttl="24h" max_ttl="720h" no_store=false

# 4. Issue a leaf (Vault generates the key) and inspect, without printing the private key.
vault write pki_int/issue/web common_name="app.example.com" ttl="24h" > leaf.json
jq -r '.data.serial_number, .data.certificate' leaf.json | head -n 3

# 5. Sign a CSR generated by the client (see config/enroll-openssl.sh).
bash config/enroll-openssl.sh

# 6. Revoke by serial and inspect the CRL / issuer metadata.
vault write pki_int/revoke serial_number="<SERIAL_NUMBER>"
vault read pki_int/cert/crl | grep -E '"(issuer|revoked_certificates)"' || true

# 7. Tidy and list.
vault write pki_int/tidy tidy_cert_store=true tidy_revoked_certs=true
vault list pki_int/issuers
```

Policies ([`policies/`](policies/)), each commented line by line:

- [`policies/pki-app-issue.hcl`](policies/pki-app-issue.hcl) — workloads: issue/sign with the
  `web` role, read the CA chain and CRL. No revoke, no role changes.
- [`policies/pki-operator.hcl`](policies/pki-operator.hcl) — CA operator: read the role and
  issuer, list certificates, revoke, read CRL, run tidy.
- [`policies/pki-root-signer.hcl`](policies/pki-root-signer.hcl) — offline root custodian:
  only `pki/root/sign-intermediate` and reading the root certificate.

```bash
vault policy write pki-app-issue   policies/pki-app-issue.hcl
vault policy write pki-operator    policies/pki-operator.hcl
vault policy write pki-root-signer policies/pki-root-signer.hcl
vault token create -policy=pki-app-issue -ttl=15m -display-name=pki-web -field=token > /tmp/pki-web.token
VAULT_TOKEN="$(cat /tmp/pki-web.token)" vault token capabilities pki_int/issue/web        # [create update]
VAULT_TOKEN="$(cat /tmp/pki-web.token)" vault token capabilities pki_int/revoke          # [deny]
```

## Verification

Read-only checks (never print private keys or raw certificates unless intended):

```bash
vault secrets list -detailed | awk 'NR==1 || /^pki/'
vault read pki_int/roles/web                    # allowed_domains, allow_subdomains, ttl, max_ttl, key_type
vault list pki_int/issuers                      # issuer refs on the intermediate mount
vault read pki_int/issuer/default               # issuer name, usage, serial_number, not_after
vault list pki_int/certs                        # serial numbers only (no_store=false certs)
vault token capabilities pki_int/issue/web       # [create update] or [deny]
```

Run the automated read-only checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

Expected: `pki/` and `pki_int/` listed with type `pki`; the role read shows `ttl` 24h and
`max_ttl` 720h and `allowed_domains` `[example.com]`; `vault list pki_int/issuers` includes
`int-2026` (or `default`); `verify.sh` prints `[OK]` for each check.

## Rotation and revocation

- **Revoke a leaf** — `vault write pki_int/revoke serial_number="<SERIAL_NUMBER>"` (or
  `vault lease revoke "<LEASE_ID>"` to revoke through the issuance lease). The CRL is rebuilt
  (unless `auto_rebuild=true`) and OCSP answers revoked immediately.
- **Renew instead of re-issue** — `vault lease renew "<LEASE_ID>"` extends the existing lease up
  to the role's `max_ttl`; clients that always re-issue get a fresh key pair and serial.
- **Rotate the intermediate (planned)** — generate a new intermediate key/CSR in `pki_int/`
  (or a new mount), sign it with the root, install it as a **new issuer** (`intermediate/set-signed`),
  name it `int-2027` (`vault patch pki_int/issuer/<NEW_ISSUER_ID> issuer_name=int-2027`), make it
  the default (`vault write pki_int/config/issuers default=int-2027`), keep the old issuer only
  to serve CRL/OCSP for outstanding leaves until they expire, then delete it.
- **Compromise of the intermediate key** — issue a new intermediate immediately, switch the
  default issuer and AIA URLs, re-issue leaves, revoke the outstanding ones, and consider
  retiring the root. Rotation is a new issuer, never "re-sign in place".
- **Rotate the root** — generate a new root (`root-2036`), cross-sign or trust the new root in
  all trust stores, sign a new intermediate, then retire the old root after its leaves expire.
- **CRL/OCSP hygiene** — `vault read pki_int/crl/rotate` forces a CRL rebuild (privileged: needs
  a root or sudo-level token on many versions; enable `auto_rebuild` (1.12+) instead), and
  `vault write pki_int/tidy tidy_cert_store=true tidy_revoked_certs=true` clears expired
  certificates and revoked entries outside the CRL window.
- **Teardown** — `vault secrets disable pki_int/` then `vault secrets disable pki/`; delete the
  policies; revoke tokens that carried them.

Full commands, including issuer rotation and verification of removal, are in
[`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `permission denied` calling `pki_int/issue/web` | Policy names `pki_int/issue/*` or misses `create`/`update`. | Grant exactly `pki_int/issue/web` (and `pki_int/sign/web` for CSR signing) with `["create", "update"]`. |
| Issue fails: `common_name not allowed` / `not an allowed domain` | `common_name` is not under `allowed_domains` or `allow_subdomains=false` and name is a subdomain. | Use `app.example.com` with `allowed_domains="example.com"` and `allow_subdomains=true`, or adjust the role deliberately. |
| `ttl is greater than the maximum allowed` | Requested `ttl` above the role's `max_ttl` (or above the issuer's `not_after`). | Request a smaller `ttl` or raise `max_ttl` in the role; remember the intermediate's remaining lifetime caps everything. |
| `certificate signed by unknown authority` on the client | Trust store only has the root, and the leaf was served without the intermediate chain. | Serve the full chain: leaf followed by `ca_chain` (`pki_int/cert/ca_chain` or `issuing_ca` + `ca_chain` from the issue response). |
| CRL fetch fails or is stale | `crl_distribution_points` not set, wrong host, or `auto_rebuild=false` and no revocation since the last CRL expired. | Set `pki_int/config/urls` with a reachable URL; enable `auto_rebuild=true` in `pki_int/config/crl` or run `vault read pki_int/crl/rotate`. |
| `set-signed` error: `certificate does not match CSR` / `not signed by this root` | Wrong CSR file, or the signing root is not the one whose chain the intermediate expects. | Re-run `sign-intermediate` with the exact `pki_int.csr`, then `set-signed` with the returned bundle; pass the full `pem_bundle`. |
| `vault write pki_int/issue/web` returns no serial or `cert/ca` is empty | Mount just enabled, no issuer yet. | Generate a root or run `intermediate/generate/internal` + `set-signed` first; confirm with `vault list pki_int/issuers`. |
| `vault write pki_int/tidy` is slow or times out | Large cert store, or tidy blocking the request. | Run-tidy returns a background operation in newer versions; check `vault read pki_int/tidy-status` or enable `pki_int/config/auto-tidy` (1.15+). |
| ACME directory returns 404 or challenges fail | ACME not configured, `config/cluster` path unset, mount lacks `Link`/`Location`/`Replay-Nonce` response headers, or role `no_store=true`. | Configure `pki_int/config/acme`, `pki_int/config/cluster path="$VAULT_ADDR/v1/pki_int"`, tune the mount with the three allowed response headers, and set `no_store=false` on the role (Vault 1.14+). |

## Security notes

- **Keep the root offline.** `pki/` exists to sign intermediates. After `sign-intermediate`,
  restrict `root/sign-intermediate` to the `pki-root-signer` policy (break-glass) or move the
  root out of the online cluster. No application policy should ever touch `pki/`.
- **Least privilege on roles.** Workloads get `issue/<role>` and nothing else; issuers,
  roles, revoke and tidy belong to operators. Never grant `pki_int/*` or `pki_int/issue/*` to
  an application; each role is a separate trust decision.
- **Keep `allow_any_name=false`.** `allow_wildcard_certificates=true`, `allow_glob_domains=true`
  and `allow_ip_sans=true` widen a role: enable them only for a role that needs them.
- **Short TTLs.** `ttl="24h"` (or less) and `max_ttl` of a few days force automation and make
  revocation a rare event. Long-lived leaves turn a key compromise into a long incident.
- **Revoke on change.** When a host is decommissioned or a key is suspected leaked, revoke the
  serial immediately, then confirm via `vault read pki_int/cert/crl` and an OCSP query.
- **Protect the CRL and AIA endpoints.** They are served unauthenticated by URL so relying
  parties can check revocation; publish them behind TLS and keep `pki_int/config/urls` accurate.
- **Audit devices** log every issue/revoke with the role and token. Alert on `issue` bursts and
  on `revoke` outside the operator's normal window.
- **ACME is an issuance API.** Require EAB (`eab_policy="always-required"`), restrict
  `allowed_roles` to what the directory may issue, and keep challenge validation inside the
  network you intend to validate against.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verify: [`verify.sh`](verify.sh) · Rotate/revoke: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling engines: [`secrets/kv/`](../kv/README.md),
  [`secrets/transit/`](../transit/README.md),
  [`secrets/database/`](../database/README.md)
- Foundations: [`vault-core/`](../../vault-core/README.md) (tokens, leases, policy language)
- Delivery: [`integrations/vault-agent/`](../../integrations/vault-agent/README.md),
  [`integrations/vault-secrets-operator/`](../../integrations/vault-secrets-operator/README.md)
- Use cases: [C1.6 internal PKI intermediate and leaf](../../use-cases/common/C1.6-internal-pki-intermediate-and-leaf.md),
  [M1.10 PKI lifecycle CRL OCSP ACME](../../use-cases/mid/M1.10-pki-lifecycle-crl-ocsp-acme.md),
  [M1.5 Terraform provider secrets at apply](../../use-cases/mid/M1.5-terraform-provider-secrets-at-apply.md)
