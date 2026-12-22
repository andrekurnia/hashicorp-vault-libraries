# TLS certificate auth method — machine identity from X.509 client certificates

`auth/cert/` shows how to let machines authenticate to Vault with a TLS client certificate
instead of a password or token: register a trusted CA as a role with subject constraints, enable
the mount, and log in over a TLS connection that presents the client certificate.

- **Vault edition:** Vault Community Edition (OSS). Works on every edition.
- **Minimum Vault version:** Vault 1.15+ for the CLI shown; the method itself has existed since
  Vault 0.4. Since Vault 1.12, certificates with SHA-1 signatures are rejected without a workaround.
- **Mount path used here:** `auth/cert/` (the default).

## What it is

The `cert` auth method authenticates a client by the **TLS client certificate presented during
the TLS handshake**. An operator registers one or more trusted CA certificates as named roles
(`auth/cert/certs/<name>`) and constrains each role with allowed subject and SAN values. When a
client connects and POSTs to `auth/cert/login`, Vault validates the certificate chain against the
role's CA, checks the constraints, optionally checks CRL/OCSP revocation, and returns a Vault token
with the role's policies and TTLs.

| Concept | One-line meaning |
|---|---|
| Role `auth/cert/certs/<name>` | A trusted CA certificate + allowed subject/SAN constraints + token settings |
| Constraints (`allowed_common_names`, `allowed_uri_sans`, …) | Which certificates signed by that CA are accepted |
| CRL `auth/cert/crls/<name>` | Revocation list (PEM or URL) checked by serial number |
| Login `auth/cert/login` | The TLS connection itself carries the certificate; optional `name` picks one role |

## When to use it / When NOT to use it

### When to use it

- **Machine identity with an existing PKI:** workloads already holding X.509 certificates issued by
  a corporate or internal CA (or Vault's own [PKI secrets engine](../../secrets/pki/README.md)).
- **Short-lived certificates from Vault PKI:** issue a 1–24h certificate, log in with it, let it
  expire — no static secret to rotate.
- **mTLS-first environments** where every service already presents a client certificate.

### When NOT to use it

- **Plain HTTP listeners or TLS listeners that do not request client certificates.** Without
  `tls_disable=false` and `tls_disable_client_certs=false` the method cannot see a certificate.
- **Humans on unmanaged devices.** Issuing client certificates to laptops is heavy; use
  [OIDC](../oidc/README.md) or [LDAP](../ldap/README.md).
- **Cloud workloads that already have a native identity.** Prefer [AWS](../aws/README.md),
  [GCP](../gcp/README.md), [Azure](../azure/README.md) or [Kubernetes](../kubernetes/README.md)
  auth; no certificate distribution needed.
- **Anyone who can get a certificate from the trusted CA.** Without `allowed_*` constraints, any
  certificate signed by the CA logs in — see "How it works" and "Security notes".

## How it works

```
  client (holds client.crt + client.key)                 operator
        │                                                   │ vault write auth/cert/certs/dev-web
        │ TLS handshake to https://<vault>:8200             │   certificate=@ca.crt
        │   presents client certificate (ClientAuth EKU)    │   allowed_common_names=dev-client
        │                                                   │   allowed_uri_sans=spiffe://…/web
        ▼                                                   │   token_policies=cert-login
 ┌──────────────────────────────────────────────────────────▼──────────────┐
 │ Vault TLS listener (tls_disable=false, tls_disable_client_certs=false)  │
 │   → POST /v1/auth/cert/login { "name": "dev-web" }                       │
 │   → role dev-web: verify chain against CA, check allowed CN / SAN,      │
 │     optional CRL/OCSP check                                               │
 │   → mint token: display_name=dev-web, policies=[default, cert-login],   │
 │     ttl=1h, max_ttl=4h                                                    │
 └───────────────────────────────────────────────────────────────────────────┘
```

Step by step:

1. The operator enables the mount, tunes `default_lease_ttl`/`max_lease_ttl`, and writes a role
   containing the PEM of a trusted CA **plus constraints** (`allowed_common_names`,
   `allowed_uri_sans`, `allowed_dns_sans`, `allowed_email_sans`, `required_extensions`, …) and the
   token settings (`token_policies`, `token_ttl`, `token_max_ttl`).
2. The client opens a TLS connection to Vault and presents its certificate. Vault's listener must
   request client certificates (`tls_disable=false`, `tls_disable_client_certs=false`).
3. The login handler matches the certificate chain to a role's CA. If `name` is supplied it checks
   only that role; if omitted it tries every role. Constraints are evaluated against the
   certificate subject and SANs.
4. If a CRL is published for the mount (or OCSP is enabled on the role), revocation is checked.
5. Vault issues a token with the role's policies, `token_ttl` and `token_max_ttl`. The certificate
   itself is not stored; it is verified again on the next login.

**Why `allowed_common_names` is critical:** the role trusts an entire CA. Everyone who can obtain
a certificate from that CA — another team's service, a developer with a test cert, an attacker who
compromised any issuance path — presents a chain that validates. Constraints are what turn "signed
by this CA" into "this specific workload": pin the common name and at least one SAN
(a SPIFFE-style URI or DNS name), and add `required_extensions` for custom OIDs when your CA
supports them. If no `allowed_*` value is configured, Vault allows any name — safe only when the
CA is dedicated to exactly this role.

## Prerequisites

- **Edition:** OSS or Enterprise; no license needed.
- **Version:** Vault 1.15+ for the CLI shown; certificates with SHA-1 signatures are unusable
  without a workaround from Vault 1.12 onward.
- **Listener:** TLS enabled (`tls_disable = false`) and client certificates requested
  (`tls_disable_client_certs = false`). Behind a TLS-terminating load balancer the proxy must pass
  the verified client certificate in a header configured on the Vault listener.
- **Certificates:** the server certificate must match the name clients use (SAN); the client
  certificate must have an `ExtKeyUsage` of `ClientAuth` or `Any` and be signed by the CA you
  register on the role.
- **Dev server enough?** Not `vault server -dev` on plain HTTP. The walkthrough starts Vault with
  in-memory storage and a TLS listener from a local config (**in-memory, local development only**)
  and generates a throwaway CA with `openssl`.
- **Tools:** `vault`, `openssl`, `jq` (optional), `curl` (optional).

## Step-by-step walkthrough

The full runnable sequence (local CA, TLS listener, init/unseal, login, negative test) is in
[`examples/basic/README.md`](examples/basic/README.md). Summary of the operator side:

```bash
export VAULT_ADDR="https://<VAULT_HOST>:8200"
export VAULT_CACERT="<VAULT_LISTENER_CA_PEM>"   # CA that signed Vault's server certificate
export VAULT_TOKEN="<ROOT_TOKEN>"

# 1. Least-privilege policies: cert-login is what logged-in clients receive;
#    cert-admin is the operator policy for managing roles, CRLs and mount settings.
vault policy write cert-login policies/cert-login.hcl
vault policy write cert-admin policies/cert-admin.hcl

# 2. Enable and tune the mount with an explicit TTL ceiling.
vault auth enable cert
vault auth tune -default-lease-ttl=1h -max-lease-ttl=4h cert/

# 3. Register the trusted CA and constrain which certificates it may authenticate.
vault write auth/cert/certs/dev-web \
  display_name="dev-web" \
  token_policies="cert-login" \
  certificate=@<CA>.crt \
  allowed_common_names="dev-client" \
  allowed_uri_sans="spiffe://local-lab/ns/dev/sa/web" \
  token_ttl=1h \
  token_max_ttl=4h

# 4. Log in by presenting the client certificate and key at the TLS layer.
vault login -method=cert \
  -client-cert=<CERT> \
  -client-key=<KEY> \
  name=dev-web
```

Notes:

- `policies=`, `ttl=` and `max_ttl=` are accepted as deprecated aliases of `token_policies`,
  `token_ttl` and `token_max_ttl`; prefer the `token_*` names.
- `name=dev-web` selects one role. Omitting `name` makes Vault try every role on the mount, which
  is convenient but widens what a certificate can match — name the role explicitly.
- `-ca-cert=<FILE>` on `vault login` is the Vault **listener** CA, not the client CA (the
  walkthrough uses `VAULT_CACERT` instead).

Files in this folder:

| File | Purpose |
|---|---|
| [`policies/cert-login.hcl`](policies/cert-login.hcl) | Login policy for clients (`auth/cert/login` create + update) |
| [`policies/cert-admin.hcl`](policies/cert-admin.hcl) | Operator: roles, CRLs and mount settings |
| [`config/role-dev-web.json`](config/role-dev-web.json) | HTTP API payload shape for `POST /v1/auth/cert/certs/dev-web` |
| [`config/vault-local-mtls.hcl`](config/vault-local-mtls.hcl) | In-memory TLS listener template with client certificates enabled |

## Verification

After the walkthrough, with an operator token:

```bash
vault read sys/auth/cert/tune
# default_lease_ttl 1h, max_lease_ttl 4h, token_type default-service

vault list auth/cert/certs
# Keys
# ----
# dev-web

vault read auth/cert/certs/dev-web
# certificate (public CA cert), allowed_common_names, allowed_uri_sans,
# token_policies, token_ttl, token_max_ttl

vault token lookup -format=json | grep -E '"(display_name|policies|ttl)"'
# after a cert login: display_name is the role's display_name, policies=[default cert-login]
```

Run the scripted checks in [`verify.sh`](verify.sh):

```bash
bash verify.sh
```

Expected output shape: `[OK] policy cert-login exists`, `[OK] policy cert-admin exists`,
`[OK] auth/cert/ mount present`, `[OK] cert role dev-web exists`, followed by tune, role metadata
(constraints and TTLs, without printing the CA certificate), CRL info, current-token and capability
lines, and `All auth/cert checks completed.` Missing policies, mount or role print `[FAIL]` and
exit non-zero.

## Rotation and revocation

- **Client certificates:** rotate at the issuing CA or with short-lived certificates from
  [secrets/pki](../../secrets/pki/README.md). Update the role's `allowed_*` constraints with
  `vault write auth/cert/certs/dev-web ...` when the subject changes.
- **Trusted CA:** replace `certificate` on the role with the new CA (or a bundle of old + new
  during a transition), then drop the old CA.
- **Revocation:** publish a CRL (`vault write auth/cert/crls/<name> crl=@<FILE>` or `url=...`) or
  enable OCSP on the role. CRL matching is by serial number only.
- **Tokens:** `vault token revoke -prefix "auth/cert/login"` revokes every token the mount issued.
- **Full removal:** delete the role, disable the mount (`vault auth disable cert/`), delete the
  policies.

Full commands and cleanup of the generated keys: [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Login fails and Vault never sees a certificate | Listener has TLS disabled or client certificates disabled | Set `tls_disable = false` and `tls_disable_client_certs = false` on the listener and restart Vault |
| `x509: certificate signed by unknown authority` from the CLI | The client does not trust the CA that signed Vault's server certificate | Export `VAULT_CACERT=<LISTENER_CA_PEM>` or pass `-ca-cert=<FILE>` |
| Login rejected although the certificate is signed by the registered CA | No `allowed_*` value matches the certificate's CN/SAN, or `required_extensions` is unsatisfied | Read the role (`vault read auth/cert/certs/<name>`) and align the certificate subject/SAN/OIDs with the constraints |
| `certificate relies on legacy Common Name field` / rejected certificate | Certificate lacks SANs, or uses a SHA-1 signature (rejected since Vault 1.12 without a workaround) | Re-issue with SANs and SHA-256 |
| Certificate chain valid but the client key is not accepted | Client certificate `ExtKeyUsage` is not `ClientAuth` or `Any` | Re-issue with the correct extended key usage |
| Login works directly but fails behind a load balancer | TLS is terminated at the proxy, so Vault never receives the client certificate | Configure the listener to accept the proxy's verified client-certificate header, and secure the proxy-to-Vault hop |
| `permission denied` right after login | Token only has `default` + `cert-login` (login path only) | Attach the workload policy to the role: `token_policies="cert-login,app-read-config"` |
| Role name not found | Role names and CRL names are normalized to lower case | Use the lower-case name (`dev-web`) |

## Security notes

- **Constraints are the access control.** Always set `allowed_common_names` and at least one SAN
  constraint (`allowed_uri_sans` or `allowed_dns_sans`) — or `required_extensions` for a custom
  OID or value. A role with a CA and no constraints authenticates *any* certificate that CA signs.
- **Prefer short-lived certificates** from a CA that enforces short lifetimes (for example Vault
  PKI with a 1–24h TTL) so a stolen key expires quickly.
- **Named role on login:** `vault login -method=cert ... name=<role>` evaluates exactly one role;
  omitting `name` tries all roles on the mount.
- **Revocation:** short TTLs are the primary control; add CRL or OCSP for certificates that must be
  invalidated early. CRLs match by serial only, so avoid mixing CRLs from CAs that reuse serials.
- **Listener trust:** leave listener-level client-certificate enforcement
  (`tls_require_and_verify_client_cert`) off unless every caller on that listener presents a
  certificate (including operator CLI calls). For cert auth, let each role own its trusted CA and
  constraints; `tls_disable_client_certs = false` only asks for a certificate, it does not require
  one at the listener.
- **TTLs everywhere:** mount 1h/4h ceiling; role `token_ttl=1h`, `token_max_ttl=4h`. Tokens are
  renewable only up to `token_max_ttl`.
- **Least privilege:** the client token carries only `cert-login`; the operator policy
  `cert-admin` is never attached to client logins.
- **Blast radius:** a leaked client key can log in until the certificate expires or is revoked and
  the role is tightened; revoke issued tokens with `vault token revoke -prefix "auth/cert/login"`.
- **Audit:** logins and role changes are recorded by Vault's audit devices — see
  [`operations/audit/README.md`](../../operations/audit/README.md) and
  [`operations/hardening/README.md`](../../operations/hardening/README.md).

## Related

- Use cases: [C1.3 — Kubernetes auth with a service account](../../use-cases/common/C1.3-kubernetes-auth-service-account.md),
  [C1.14 — lease, renew and revoke basics](../../use-cases/common/C1.14-lease-renew-revoke-basics.md),
  [C1.15 — token and policy troubleshooting](../../use-cases/common/C1.15-token-policy-troubleshooting.md).
- Sibling auth methods: [approle](../approle/README.md), [kubernetes](../kubernetes/README.md),
  [jwt](../jwt/README.md), [aws](../aws/README.md), [gcp](../gcp/README.md),
  [azure](../azure/README.md), [userpass](../userpass/README.md), [oidc](../oidc/README.md),
  [ldap](../ldap/README.md), [github](../github/README.md).
- PKI and identity: [secrets/pki](../../secrets/pki/README.md),
  [secrets/identity](../../secrets/identity/README.md), [vault-core](../../vault-core/README.md).
- Operations: [operations/hardening](../../operations/hardening/README.md),
  [operations/audit](../../operations/audit/README.md).
