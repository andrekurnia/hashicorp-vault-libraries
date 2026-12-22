# Kubernetes auth method — service account tokens as workload identity

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ recommended. The `audience` role field and
the `disable_local_ca_jwt` config field exist since **Vault 1.9**; relying on Vault's in-cluster
automatic local CA certificate and local service account token (without passing
`token_reviewer_jwt` / `kubernetes_ca_cert`) requires **Vault 1.9.3+**. Recent releases of the
Kubernetes auth plugin (v0.22+) log a warning at login when a role has no `audience` set. The pod
side needs a Kubernetes 1.21+ cluster (projected, time-bound service account tokens).

## What it is

The **Kubernetes auth method** lets a pod authenticate to Vault with the **Kubernetes ServiceAccount
JWT** that Kubernetes already mounts into it. Vault verifies the JWT through the Kubernetes
**TokenReview API** (and checks the role's bindings: service account name, Kubernetes namespace,
audience), then issues a short-lived, least-privilege Vault token. No SecretID, password or static
token needs to be distributed to the workload — the pod's identity *is* the credential, and
Kubernetes rotates it automatically.

## When to use it / When NOT to use it

**Use it when:**

- Your workload runs in a Kubernetes cluster (or a Kubernetes-hosted platform) and has a dedicated
  ServiceAccount.
- You want zero static credentials: the app uses a projected, audience-scoped, short-lived JWT and
  Vault does the rest.
- You want Vault tokens scoped to one ServiceAccount in one Kubernetes namespace, with short TTLs.

**Do NOT use it when:**

- The workload runs outside Kubernetes: use [AppRole](../approle/README.md), [JWT](../jwt/README.md)
  or [OIDC](../oidc/README.md) instead.
- A human is logging in: use [OIDC](../oidc/README.md) or [LDAP](../ldap/README.md).
- You plan to share one ServiceAccount across many apps or Kubernetes namespaces — that collapses
  the blast radius to "everything that SA can do". Give each app its own ServiceAccount.
- The cluster cannot project audience-scoped tokens (very old Kubernetes): fix the platform first.

## How it works

```
 Pod (ServiceAccount "app")                    Vault (auth/kubernetes/)                  Kubernetes API
 ──────────────────────────                    ────────────────────────                  ──────────────
 projected SA token (aud "vault", 10m) ──┐
                                         ▼
 vault write auth/kubernetes/login role=app jwt=... ──► 1. role lookup: bound SA name/namespace,
                                                              audience, policies, TTLs
                                                         2. TokenReview(reviewer JWT or caller JWT) ──► validates JWT,
                                                            signature, audience, expiry
                                                         3. checks role bindings against the
                                                            returned ServiceAccount identity
                                                         4. issues Vault token (15m, max 1h, app-read-config) ◄─┘
 pod uses token ──► KV read secret/data/app/config
```

| Role field | Purpose in this folder |
|---|---|
| `bound_service_account_names` | `["app"]` — only the ServiceAccount named `app` may log in. Never `"*"` in production. |
| `bound_service_account_namespaces` | `["default"]` — only from the `default` Kubernetes namespace. |
| `audience` | `"vault"` — the JWT must carry this audience; prevents tokens issued for other purposes from being replayed to Vault. |
| `token_policies` | `["app-read-config"]` — read-only KV access (+ `default` self-service). |
| `token_ttl` / `token_max_ttl` | `15m` / `1h` — short-lived tokens, hard capped. |

Vault-side config (`auth/kubernetes/config`):

| Config field | Purpose |
|---|---|
| `kubernetes_host` | Base URL of the Kubernetes API server (required). |
| `kubernetes_ca_cert` | PEM CA certificate for the API server. When unset and Vault runs in a pod, Vault uses its local CA file. |
| `token_reviewer_jwt` | Token Vault uses to call TokenReview. When unset, Vault uses its local service account token (in-cluster, 1.9.3+) or the JWT submitted in the login payload. |
| `disable_local_ca_jwt` | `true` disables the in-cluster defaults (local CA file and local service account token); Vault then uses `kubernetes_ca_cert` / `token_reviewer_jwt`, or the system trust store when the CA is unset. |

Writing `auth/kubernetes/config` only stores and validates the configuration locally (the CA PEM is
parsed if given); it does **not** contact the Kubernetes API. That is why the offline part of the
walkthrough can run against a dev server without a cluster; a real login needs a real cluster.

## Prerequisites

- Vault OSS 1.15+ with the `vault` CLI on `PATH`; `jq` optional.
- **Part A (offline):** only `vault server -dev` (in-memory, local development only). Policies, role,
  config payload and capability probes work without Kubernetes.
- **Part B (real login):** a Kubernetes 1.21+ cluster, `kubectl` with permission to create a
  ServiceAccount, Deployment and a `system:auth-delegator` binding, and a Vault server that can
  reach the cluster's API server.
- Files:
  - [`policies/app-read-config.hcl`](policies/app-read-config.hcl) — read-only KV v2 consumer attached to
    issued tokens.
  - [`policies/kubernetes-login.hcl`](policies/kubernetes-login.hcl) — permits `auth/kubernetes/login`
    from an already-tokenized caller (bootstrap/test only).
  - [`config/kubernetes-role-app.json`](config/kubernetes-role-app.json) — role payload.
  - [`config/configure-kubernetes-auth.sh`](config/configure-kubernetes-auth.sh) — registers the
    Kubernetes API endpoint from a reviewer token and CA file (operator script).
  - [`config/kubernetes/app-serviceaccount-deployment.yaml`](config/kubernetes/app-serviceaccount-deployment.yaml) —
    ServiceAccount + Deployment that projects an audience-scoped token to the conventional path.

## Step-by-step walkthrough

Full ordered instructions, including the real-cluster section, are in
[`examples/basic/README.md`](examples/basic/README.md). Summary:

1. Start the dev server, then `vault auth enable kubernetes` and
   `vault auth tune -default-lease-ttl=15m -max-lease-ttl=1h kubernetes/`.
2. Enable KV v2 at `secret/` (`-default-lease-ttl=1h -max-lease-ttl=24h`), write one placeholder,
   and write the two policies.
3. Write the auth config with placeholders (no cluster contact):
   `vault write auth/kubernetes/config kubernetes_host="https://<K8S_API_SERVER>:6443" kubernetes_ca_cert=@k8s-ca.crt token_reviewer_jwt=@"<REVIEWER_JWT_FILE>" disable_local_ca_jwt=true`.
4. Create role `app` from [`config/kubernetes-role-app.json`](config/kubernetes-role-app.json).
5. Read the role and config back (metadata only), and probe capabilities with `vault token
   capabilities`.
6. **Part B, on a real cluster:** create a reviewer ServiceAccount bound to `system:auth-delegator`,
   re-run the auth config as root against the real `kubernetes_host`, CA and reviewer token, apply
   the YAML, `kubectl exec` into the pod and log in:

```bash
# Inside the pod: log in with the mounted, audience-scoped service account token.
vault write -field=token auth/kubernetes/login role=app \
  jwt="$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)" > /tmp/k8s-token

# Use the issued token: read-only access to one KV secret.
VAULT_TOKEN="$(cat /tmp/k8s-token)" vault kv get secret/app/config
```

## Verification

Run the read-only check script and compare with the expected shapes:

```bash
bash verify.sh
```

Expected output shape:

- `[OK] kubernetes/ auth mount present` with `default_lease_ttl` `900` and `max_lease_ttl` `3600`.
- `[OK] policy app-read-config exists`, `[OK] policy kubernetes-login exists`.
- Config fields (no CA PEM, no reviewer JWT): `"kubernetes_host"`, `"disable_local_ca_jwt": true`,
  `"token_reviewer_jwt_set": true`.
- Role fields: `"bound_service_account_names": ["app"]`,
  `"bound_service_account_namespaces": ["default"]`, `"audience": "vault"`,
  `"token_policies": ["app-read-config"]`, `"token_ttl": 900`, `"token_max_ttl": 3600`.
- Capability probes for the current token on `secret/data/app/config` and
  `auth/kubernetes/login`.

`verify.sh` never prints the reviewer JWT, issued tokens or secret values — only mount, config, role,
policy and token metadata. On a live cluster, `kubectl get sa,deploy -n default` and a pod login
confirm the end-to-end flow.

## Rotation and revocation

- **Rotate the reviewer credential:** create a new token for the reviewer ServiceAccount (or switch
  to having Vault use the caller's own JWT with `disable_local_ca_jwt=true` and no
  `token_reviewer_jwt`), re-run `vault write auth/kubernetes/config ...` with the new file, then
  invalidate the old ServiceAccount token in Kubernetes.
- **Rotate the audience:** change the projected token `audience` in the Deployment and the role's
  `audience` together; old tokens keep working until `token_ttl`/`token_max_ttl` expires.
- **Revoke issued tokens:** `vault token revoke -mode=path "auth/kubernetes/login"` (Vault 1.15+) or
  per accessor with `vault list auth/token/accessors` (sudo) → `vault token revoke -accessor <ACCESSOR>`.
- **Revoke leases** created by those tokens: `vault lease revoke "<LEASE_ID>"` or
  `vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"`.
- **Disable the method:** `vault auth disable kubernetes/` — revokes every token it issued and
  deletes its roles and config.

Exact commands are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Login returns `permission denied` (Vault log: `login unauthorized`) although role bindings look right | The JWT's `aud` claim does not include the role's `audience` — the classic case is the default auto-mounted ServiceAccount token, whose audience is the Kubernetes API server. | Project the token with `audience: vault` (see the YAML) and keep the role's `audience` identical. |
| Login fails with `service account name not authorized` | `bound_service_account_names` does not include the pod's ServiceAccount name. | Use the dedicated `app` ServiceAccount, or update the role binding deliberately. |
| Login fails with `namespace not authorized` | The pod runs in a Kubernetes namespace not listed in `bound_service_account_namespaces`. | Deploy into `default`, or add the Kubernetes namespace to the role. |
| Login fails with `invalid role name "app"` | Role does not exist at that name or was deleted. | `vault list auth/kubernetes/role` and use `role=app` (or create the role again). |
| `permission denied` from TokenReview / `cannot validate token` at login | Reviewer credential lacks `system:auth-delegator`, or `token_reviewer_jwt` expired or was revoked, or `kubernetes_host`/CA are wrong. | Re-issue the reviewer ServiceAccount token bound to `system:auth-delegator`; check `kubernetes_host`, CA PEM and that Vault can reach the API server. |
| Config write rejected with CA/certificate error | `kubernetes_ca_cert` is not a valid PEM (placeholder not replaced, or line endings lost). | Pass `kubernetes_ca_cert=@/path/to/k8s-ca.crt`; ensure a trailing newline. |
| Pod login fails inside the cluster but config looks fine | Vault runs in a pod and picked the local CA/JWT defaults, or `disable_local_ca_jwt=true` without explicit CA/reviewer. | Choose one model explicitly: either in-cluster defaults (Vault 1.9.3+, no CA/reviewer passed) or `disable_local_ca_jwt=true` with CA + reviewer JWT. |
| Warning in Vault logs that the role has no `audience` | Recent Kubernetes auth plugin releases warn when `audience` is unset. | Set `audience` on the role and project tokens with the same audience. |

## Security notes

- **Least privilege on the Vault side:** issued tokens carry only `app-read-config` (+ `default`),
  live `15m` and are hard-capped at `1h`. The role binds exactly one ServiceAccount name in exactly
  one Kubernetes namespace and one audience.
- **Least privilege on the Kubernetes side:** the *reviewer* identity for Vault needs only the
  built-in `system:auth-delegator` ClusterRole (TokenReview), bound to a dedicated ServiceAccount.
  Prefer short-lived projected tokens for the reviewer too (Vault 1.9.3+ in-cluster defaults or
  explicit rotation); avoid long-lived Secret-based reviewer tokens.
- **Always set `audience`.** Without it, any valid ServiceAccount token from the cluster — including
  tokens minted for other systems — can be replayed to Vault. With it, only tokens minted for
  `audience: vault` pass TokenReview.
- **Never bind `"*"`** for ServiceAccount names or Kubernetes namespaces. One ServiceAccount per app
  keeps the blast radius at "what this pod may read".
- **Blast radius:** a stolen Vault token reads one KV secret until it expires (max 1h). A stolen
  projected pod JWT can only obtain that same token until the JWT expires (10m in the YAML).
- **Rotate by TTL:** short token TTLs and short projected-token lifetimes mean rotation is automatic;
  revocation is still available by path or accessor for incidents.
- Enterprise-only controls (multi-tenant isolation, policy-as-code guardrails, MFA) are out of
  scope here and live under `operations/enterprise/`.

## Related

- Use cases: [C1.3 Kubernetes auth with a service account](../../use-cases/common/C1.3-kubernetes-auth-service-account.md) ·
  [C1.14 lease renew and revoke basics](../../use-cases/common/C1.14-lease-renew-revoke-basics.md)
- Integrations: [Vault Agent](../../integrations/vault-agent/README.md) ·
  [Agent Injector](../../integrations/agent-injector/README.md) ·
  [Vault Secrets Operator](../../integrations/vault-secrets-operator/README.md) ·
  [M1.2 Agent Injector annotations](../../use-cases/mid/M1.2-agent-injector-annotations.md) ·
  [H1.6 Zero-trust Kubernetes](../../use-cases/heavy/H1.6-zero-trust-k8s-multi-cluster.md)
- Sibling auth methods: [Token](../token/README.md) · [AppRole](../approle/README.md) ·
  [JWT](../jwt/README.md) · [OIDC](../oidc/README.md) · [LDAP](../ldap/README.md)
- Foundations: [vault-core](../../vault-core/README.md)
- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md) · Verification:
  [`verify.sh`](verify.sh) · Rotation/revocation: [`rotate-revoke.md`](rotate-revoke.md)
