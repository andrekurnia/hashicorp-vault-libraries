# Kubernetes auth method — basic walkthrough

Ordered walkthrough for the `auth/kubernetes/` folder. Run every block from the `auth/kubernetes/`
folder of this repository (`cd auth/kubernetes`).

It has two parts:

- **Part A — offline, no cluster needed.** Runs against a throwaway in-memory dev server
  (`vault server -dev`, in-memory, local development only): mount, tune, policies, config payload,
  role, capability probes and `verify.sh`. Writing `auth/kubernetes/config` stores and validates
  the configuration locally and does **not** contact Kubernetes.
- **Part B — real login against a Kubernetes 1.21+ cluster.** Requires a cluster where you can
  create a ServiceAccount, a Deployment and a `system:auth-delegator` binding, plus a Vault server
  reachable from both your workstation and the pod. Nothing in Part B runs against production
  without your explicit choice of cluster and Vault address — treat it as a lab exercise.

Tokens and reviewer credentials are written to `/tmp` with `chmod 600` and never echoed.

## Part A — offline: mount, policy, role

### A1. Start the dev server and point the CLI at it

```bash
# Terminal 1: in-memory dev server. DEV MODE ONLY: unsealed, in-memory storage.
vault server -dev -dev-root-token-id="<ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

```bash
# Terminal 2: operator environment for the setup commands.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status
```

Expected: `Sealed false`, `Storage type inmem`.

### A2. Enable and tune the Kubernetes auth mount

```bash
# Enable at auth/kubernetes/ with explicit default and max lease TTLs.
vault auth enable kubernetes
vault auth tune -default-lease-ttl=15m -max-lease-ttl=1h kubernetes/

vault auth list -detailed | awk 'NR<=2 || /^kubernetes\//'
```

Expected: `kubernetes/` listed with `default_lease_ttl` `15m0s` (900s) and `max_lease_ttl` `1h0s`
(3600s), matching the role's `token_ttl` and `token_max_ttl`.

### A3. KV v2 mount, one placeholder secret and the policies

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/app/config endpoint="https://<APP_ENDPOINT>" timeout="30s"

# app-read-config  - read-only KV consumer attached to tokens issued by role "app"
# kubernetes-login - permits auth/kubernetes/login from an already-tokenized caller (tests/bootstrap)
vault policy write app-read-config policies/app-read-config.hcl
vault policy write kubernetes-login policies/kubernetes-login.hcl

vault policy list
```

### A4. Store the auth configuration (no cluster contact)

In Part A we store the API server URL as a placeholder with `disable_local_ca_jwt=true` and no CA
or reviewer credential (both are added in Part B). This succeeds offline because Vault only stores
and validates the payload.

```bash
vault write auth/kubernetes/config \
  kubernetes_host="https://<K8S_API_SERVER>:6443" \
  disable_local_ca_jwt=true

# Read back only the non-sensitive fields (the CA PEM, if any, is never printed here).
vault read -format=json auth/kubernetes/config \
  | grep -E '"(kubernetes_host|disable_local_ca_jwt|token_reviewer_jwt_set|disable_iss_validation)"'
```

Expected: `"kubernetes_host": "https://<K8S_API_SERVER>:6443"`, `"disable_local_ca_jwt": true`,
`"token_reviewer_jwt_set": false`.

### A5. Create role `app`

Binds exactly one ServiceAccount name in one Kubernetes namespace, one audience, one policy, and
caps token lifetime at 1 hour.

```bash
# Same payload as config/kubernetes-role-app.json, sent as JSON on stdin.
vault write auth/kubernetes/role/app - < config/kubernetes-role-app.json
vault read auth/kubernetes/role/app
```

Equivalent with CLI flags (use one or the other):

```bash
vault write auth/kubernetes/role/app \
  bound_service_account_names="app" \
  bound_service_account_namespaces="default" \
  audience="vault" \
  token_policies="app-read-config" \
  token_ttl=15m token_max_ttl=1h token_type=service
```

Expected role fields: `bound_service_account_names [app]`,
`bound_service_account_namespaces [default]`, `audience vault`, `token_policies [app-read-config]`,
`token_ttl 15m`, `token_max_ttl 1h`.

> Important: because the role sets `audience="vault"`, the JWT presented at login must carry the
> `vault` audience. The default auto-mounted pod token carries the Kubernetes API server audience
> and will be rejected — the Deployment in
> [`config/kubernetes/app-serviceaccount-deployment.yaml`](../../config/kubernetes/app-serviceaccount-deployment.yaml)
> projects a 10-minute token with `audience: vault` to the conventional path.

### A6. Probe capabilities and run the offline verification

```bash
for path in secret/data/app/config auth/kubernetes/login auth/kubernetes/role/app auth/kubernetes/config; do
  printf '  %-34s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

bash verify.sh
```

Expected: the current root token reports `["root"]` on every path (a non-root operator token would
report its granted capabilities); `verify.sh` prints `[OK]` lines for the mount, policies, config
fields and role fields.

## Part B — real login against a Kubernetes cluster

Prerequisites: `kubectl` pointing at a Kubernetes 1.21+ lab cluster with permissions to create
ServiceAccounts, ClusterRoleBindings and Deployments; Vault (Part A dev server is fine for a first
try) reachable at `VAULT_ADDR` from both your workstation and the pod; `VAULT_TOKEN` still exported
as the operator token.

### B1. Create the reviewer identity in Kubernetes

Vault needs a Kubernetes credential allowed to call the TokenReview API: the built-in
`system:auth-delegator` ClusterRole bound to a dedicated ServiceAccount.

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: vault-reviewer
  namespace: default
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: vault-reviewer-auth-delegator
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: system:auth-delegator
subjects:
  - kind: ServiceAccount
    name: vault-reviewer
    namespace: default
EOF

# Short-lived reviewer token (1 hour) and the cluster CA certificate, both chmod 600.
umask 077
kubectl create token vault-reviewer -n default --duration=1h > /tmp/reviewer-token
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' \
  | base64 -d > /tmp/k8s-ca.crt
chmod 600 /tmp/reviewer-token /tmp/k8s-ca.crt
```

### B2. Point Vault at the real cluster

```bash
export K8S_HOST="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')"

# Either run the operator script from config/ ...
export K8S_HOST K8S_CA_CERT=/tmp/k8s-ca.crt K8S_REVIEWER_JWT_FILE=/tmp/reviewer-token
bash config/configure-kubernetes-auth.sh

# ... or run the equivalent command directly.
vault write auth/kubernetes/config \
  kubernetes_host="$K8S_HOST" \
  kubernetes_ca_cert=@/tmp/k8s-ca.crt \
  token_reviewer_jwt=@/tmp/reviewer-token \
  disable_local_ca_jwt=true

vault read -format=json auth/kubernetes/config \
  | grep -E '"(kubernetes_host|disable_local_ca_jwt|token_reviewer_jwt_set)"'
```

Expected: `"token_reviewer_jwt_set": true`, `"disable_local_ca_jwt": true`, and
`kubernetes_host` equal to the API server URL.

### B3. Deploy the app ServiceAccount and pod

```bash
# Replace the placeholder image with any image that ships the vault CLI (here the official image).
sed "s|<APP_IMAGE>|hashicorp/vault:1.15|" config/kubernetes/app-serviceaccount-deployment.yaml \
  | kubectl apply -f -

kubectl rollout status deployment/app -n default
kubectl get pod -n default -l app=demo-app
```

The pod runs with ServiceAccount `app`, `automountServiceAccountToken: false`, and a projected token
with `audience: vault` and `expirationSeconds: 600` mounted at
`/var/run/secrets/kubernetes.io/serviceaccount/token`.

### B4. Log in from inside the pod

```bash
kubectl exec -it -n default deploy/app -- sh
```

Inside the pod shell:

```sh
# Point the CLI at Vault; add VAULT_CACERT=/path/to/ca.pem if Vault uses a private CA.
export VAULT_ADDR="https://<VAULT_ADDR>"

# Log in with the mounted, audience-scoped service account token.
vault write -field=token auth/kubernetes/login role=app \
  jwt="$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)" > /tmp/k8s-token
chmod 600 /tmp/k8s-token

# Metadata only: policies, TTL, renewable flag.
vault token lookup -format=json "$(cat /tmp/k8s-token)" \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl)"'

# Use the issued token: read-only access to the app's own config secret.
VAULT_TOKEN="$(cat /tmp/k8s-token)" vault kv get secret/app/config

# Confirm the boundary: no write access.
VAULT_TOKEN="$(cat /tmp/k8s-token)" vault kv put secret/app/config timeout="60s" || echo "write denied as expected"
exit
```

Expected: `"policies"` contains `app-read-config` and `default`, `"ttl"` at most `900`; the read
succeeds; the write prints `permission denied` and `write denied as expected`.

Negative check (optional, from your workstation): the token is bound to role `app` — an invalid JWT
is rejected with `permission denied`:

```bash
vault write auth/kubernetes/login role=app jwt="not-a-jwt" || echo "invalid JWT rejected as expected"
```

## Verify

```bash
bash verify.sh
```

See [`../../verify.sh`](../../verify.sh) for each read-only check: auth mount and its TTLs, policies,
config fields (no CA PEM, no reviewer JWT), role fields, KV metadata, current token metadata and
capability probes.

## Rotate / revoke / tear down

Full rotation of the reviewer credential, audience and role, revocation of tokens and leases, and
cleanup of the Kubernetes objects are in [`../../rotate-revoke.md`](../../rotate-revoke.md).

## What just happened

- The pod held no Vault token at rest. Kubernetes projected a 10-minute ServiceAccount JWT with
  audience `vault`; Vault validated it through TokenReview using the least-privilege reviewer
  ServiceAccount (`system:auth-delegator` only), checked the role bindings (name `app`, namespace
  `default`, audience `vault`) and issued a token valid for `15m`, capped at `1h`, carrying only
  `app-read-config` and `default`.
- The audience binding is what stops a service account token minted for another purpose from being
  replayed to Vault. The reviewer credential never leaves the operator workstation or Vault.
- Blast radius: the issued token reads one KV secret (plus self lookup/renew/revoke from `default`);
  the projected JWT can obtain that same token only while it is valid.
