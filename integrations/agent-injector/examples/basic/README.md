# Agent Injector basics — annotated pods, Kubernetes auth and rendered secret files

This walkthrough runs the Vault Agent Injector and a dev-mode Vault server inside a local
Kubernetes cluster (kind or minikube) and deploys a pod that receives two secret files
from Vault. The Vault server comes from `server.dev.enabled=true` in the Vault Helm chart:
it is an **in-memory dev server for local development only** — unsealed, with a fixed dev
root token, and it loses everything on restart. Read [`../../README.md`](../../README.md)
before adapting any of this to a real cluster.

You will:

1. create a local cluster and a namespace,
2. install Vault (dev mode) plus the injector with Helm,
3. port-forward Vault to your workstation and enable Kubernetes auth,
4. write the `app-secrets` policy and the `app` role with explicit TTLs,
5. store the KV v2 config secret and deploy the annotated pod,
6. inspect the injected init container, sidecar and secret file names,
7. run `verify.sh` and then the rotation/revocation runbook.

## Prerequisites

- A local Kubernetes cluster: kind (Docker) or minikube, about 2 CPUs and 2 GiB RAM free
- `kubectl` pointed at that cluster (`kubectl cluster-info`)
- Helm 3.6 or newer (`helm version`) — the Vault Helm chart documents Helm 3.6+ for this flow
- `vault` CLI 1.15 or newer (`vault version`)
- Local port `8200` free for `kubectl port-forward`
- Network access to pull the Vault Helm chart and the `hashicorp/vault`, `hashicorp/vault-k8s` and `busybox` images
- Run every command from `integrations/agent-injector/examples/basic`

## Step 1 — create the cluster and namespace

```bash
# kind (or run `minikube start --profile vault-lab` instead and skip the kind line)
kind create cluster --name vault-lab
kubectl cluster-info

export K8S_NS="vault-lab"
kubectl create namespace "$K8S_NS"
```

## Step 2 — install Vault (dev mode) and the injector

```bash
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp

# IN-MEMORY, LOCAL DEVELOPMENT ONLY: server.dev.enabled=true runs a Vault dev server in
# the cluster. Its dev root token comes from server.dev.devRootToken (default "root").
# This single release installs the Vault StatefulSet (pod vault-0) and the injector
# Deployment (pods labelled app.kubernetes.io/name=vault-agent-injector).
helm install vault hashicorp/vault \
  --namespace "$K8S_NS" \
  --set "server.dev.enabled=true"

kubectl --namespace "$K8S_NS" wait --for=condition=Ready pod/vault-0 --timeout=180s
kubectl --namespace "$K8S_NS" get pods
```

You should see `vault-0` and a `vault-agent-injector-...` pod, both `Running`. Because the
injector belongs to the same release as the server, it targets
`http://vault.vault-lab.svc:8200` automatically; no `externalVaultAddr` is needed here.

## Step 3 — port-forward Vault and export CLI settings

```bash
# Terminal 2 — keep the tunnel open while you work.
kubectl --namespace "$K8S_NS" port-forward service/vault 8200:8200
```

```bash
# Terminal 3 — from integrations/agent-injector/examples/basic.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"    # dev root token configured by server.dev.devRootToken
vault status
```

`VAULT_ADDR` here is only for your `vault` CLI through the tunnel. The injector and the
injected agent use the in-cluster service address, never `127.0.0.1`.

## Step 4 — enable Kubernetes auth in Vault

```bash
vault auth enable kubernetes

# Vault (pod vault-0) reviews the pods' service account tokens with Kubernetes itself:
# it reads its own service account token and CA from the pod, so only kubernetes_host is
# needed for this in-cluster dev setup. On a Vault outside the cluster you would also
# supply token_reviewer_jwt and kubernetes_ca_cert.
vault write auth/kubernetes/config \
  kubernetes_host="https://kubernetes.default.svc:443"
```

## Step 5 — write the policy and the `app` role

```bash
vault policy write app-secrets ../../policies/app-secrets.hcl

# The role binds one namespace + one service account and caps token lifetime explicitly.
# token_num_uses=0 is required because the injected Vault Agent auto-auth does not
# support tokens with a limited number of uses.
vault write auth/kubernetes/role/app \
  bound_service_account_names="app" \
  bound_service_account_namespaces="$K8S_NS" \
  token_policies="app-secrets" \
  token_ttl="20m" \
  token_max_ttl="1h" \
  token_num_uses=0
```

## Step 6 — store the config secret and deploy the annotated pod

```bash
vault kv put secret/app/config \
  username="app" \
  password="changeme" \
  endpoint="https://api.internal.example"

sed "s#<K8S_NS>#$K8S_NS#g" ../../config/serviceaccount.yaml | kubectl apply -f -

# Build a lab copy of the manifest. Three edits, all done by sed:
#  - <K8S_NS> -> the namespace you created
#  - drop the tls-secret annotation: the lab Vault is plain HTTP inside the cluster.
#    Against a TLS-enabled Vault keep it and create the <K8S_TLS_SECRET> Secret with
#    the CA certificate first.
#  - drop the three db-creds annotations: they point at database/creds/app, and a stock
#    dev server has no database secrets engine, so the init container would retry forever.
#    With the database engine and role `app` configured, apply deployment.yaml as-is.
sed -e "s#<K8S_NS>#$K8S_NS#g" \
    -e '/tls-secret/d' \
    -e '/agent-inject-secret-db-creds/d' \
    -e '/agent-inject-template-db-creds/,/{{- end }}/d' \
    -e '/agent-inject-perms-db-creds/d' \
    ../../config/deployment.yaml | kubectl apply -f -

kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s
kubectl --namespace "$K8S_NS" get pods -l app=app
```

The pod should report `2/2` ready: the `app` container plus the injected `vault-agent`
sidecar (the `vault-agent-init` init container has completed). The injector added both
when the pod was created, based on the `vault.hashicorp.com/*` annotations.

## Step 7 — inspect what was injected (names and metadata only)

```bash
POD="$(kubectl --namespace "$K8S_NS" get pods -l app=app -o jsonpath='{.items[0].metadata.name}')"

# Init container and sidecar added by the injector.
kubectl --namespace "$K8S_NS" get pod "$POD" -o jsonpath='init: {range .spec.initContainers[*]}{.name}{" "}{end}{"\n"}'
kubectl --namespace "$K8S_NS" get pod "$POD" -o jsonpath='containers: {range .spec.containers[*]}{.name}{" "}{end}{"\n"}'

# Rendered file names and permissions only. Never cat, hexdump or paste these files.
kubectl --namespace "$K8S_NS" exec "$POD" -c app -- ls -l /vault/secrets

# The sidecar's memory picture: init container ran first, sidecar keeps the files fresh.
kubectl --namespace "$K8S_NS" get pod "$POD" -o jsonpath='init={range .status.initContainerStatuses[*]}{.name}{" "}{end}{"\n"}'
```

Expected: init container `vault-agent-init`, containers `app vault-agent`, and one file
under `/vault/secrets`: `app-config`, mode `-rw-------` because of the
`agent-inject-perms-app-config` annotation. With the full [`../../config/deployment.yaml`](../../config/deployment.yaml)
(and a configured database secrets engine plus role `app`, see
[`../../../../secrets/database/README.md`](../../../../secrets/database/README.md)) a second
file `db-creds` appears, rendered from the leased `database/creds/app` credentials and
re-fetched by the sidecar at about 90% of the lease TTL.

## Step 8 — verify

```bash
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only and prints no secret values. It checks
the Vault side (`vault read auth/kubernetes/role/app`, the Kubernetes auth config, the
policy's paths and the KV metadata) and the cluster side with `kubectl get` only: the
injector pod, the pod's injection annotations, its `vault-agent-init` init container, its
`vault-agent` sidecar and each container's ready state. It never runs `kubectl exec` and
never reads `/vault/secrets`.

## Step 9 — rotate, revoke and tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md): rolling restart to rotate agent
tokens, revoking Kubernetes-auth tokens by accessor, rewriting the role and policy,
rotating the KV secret, revoking database leases, uninstalling the Helm release and
deleting the local cluster.

## What just happened (why it is designed this way)

- **The application never talks to Vault.** The injector's webhook added an init container
  that renders secrets before `app` starts and a sidecar that keeps renewing leases and
  re-rendering files. The app only reads `/vault/secrets`.
- **Kubernetes auth binds one namespace and one service account.** The role accepts tokens
  only from service account `app` in `$K8S_NS`, so another namespace or account
  cannot log in even with the same name.
- **Explicit TTLs on the role.** Agent tokens live `20m` and are renewed up to `1h`, then
  the agent logs in again. `token_num_uses=0` is mandatory for auto-auth.
- **The policy is read-only and narrow.** `app-secrets` reads one KV v2 secret, its
  metadata, one metadata listing and one dynamic database role. No wildcards, no writes,
  no token creation.
- **KV v2 paths and template fields differ from v1.** `secret/data/app/config` returns
  values under `.Data.data`; dynamic `database/creds/app` returns `.Data.username` and
  `.Data.password` and creates a new lease on every read.
- **Rendered files are owner-only.** The `agent-inject-perms-*` annotations set `0600`;
  without them the injector uses its default permissions. The lab copy dropped the
  `db-creds` annotations because a dev server has no database engine: a template pointing
  at a missing path makes the agent retry (and with `exitOnRetryFailure: true` exit), so
  every secret annotation you keep must resolve.
- **Init container first, sidecar after.** `agent-pre-populate` (default `true`) guarantees
  the files exist before the app starts; for `Job`/`CronJob` workloads the
  `vault.hashicorp.com/agent-pre-populate-only: "true"` annotation keeps the init container
  and omits the sidecar.
