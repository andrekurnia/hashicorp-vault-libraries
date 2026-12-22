# Vault Secrets Operator basics — sync KV, issue PKI and lease dynamic credentials

This walkthrough runs the Vault Secrets Operator (VSO) and a dev-mode Vault server inside
a local Kubernetes cluster (kind or minikube). The Vault server comes from
`server.dev.enabled=true` in the Vault Helm chart: it is an **in-memory dev server for
local development only** — unsealed, with a fixed dev root token, and it loses everything
on restart. The PKI mount below is a single self-signed lab mount; production uses an
intermediate signed by an offline root ([`../../../../secrets/pki/README.md`](../../../../secrets/pki/README.md)).
Read [`../../README.md`](../../README.md) before adapting any of this to a real cluster.

You will:

1. create a local cluster and two namespaces (`vault` for the server, `vault-lab` for the app objects),
2. install the Vault dev server and the `hashicorp/vault-secrets-operator` chart,
3. port-forward Vault to your workstation and configure Kubernetes auth, policy and role,
4. store the KV v2 config secret and create a lab PKI mount with the role `web-role`,
5. apply `VaultConnection`, `VaultAuth`, `VaultStaticSecret` and `VaultPKISecret`,
6. inspect custom-resource conditions and destination Secret key names,
7. run `verify.sh` and then the rotation/revocation runbook.

## Prerequisites

- A local Kubernetes cluster: kind (Docker) or minikube, about 2 CPUs and 2 GiB RAM free
- Kubernetes 1.23+ and Helm 3.7+ (the versions the VSO installation docs state)
- `kubectl` pointed at that cluster (`kubectl cluster-info`) and `vault` CLI 1.15+
- Local port `8200` free for `kubectl port-forward`
- Network access to pull the Vault Helm chart, the VSO Helm chart and the Vault image
- Run every command from `integrations/vault-secrets-operator/examples/basic`

## Step 1 — create the cluster and namespaces

```bash
# kind (or run `minikube start --profile vault-lab` instead and skip the kind line)
kind create cluster --name vault-lab
kubectl cluster-info

export K8S_NS="vault-lab"
kubectl create namespace "$K8S_NS"
```

`vault` holds the Vault server, `vault-secrets-operator` holds the operator (the Helm
namespace the VSO docs use), and `$K8S_NS` holds the app's ServiceAccount, custom
resources and destination Secrets.

## Step 2 — install Vault (dev mode) and the Vault Secrets Operator

```bash
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp

# IN-MEMORY, LOCAL DEVELOPMENT ONLY: dev-mode Vault server in namespace "vault".
# injector.enabled=false keeps this lab focused on the operator.
helm install vault hashicorp/vault \
  --namespace vault \
  --create-namespace \
  --set "server.dev.enabled=true" \
  --set "injector.enabled=false"
kubectl --namespace vault wait --for=condition=Ready pod/vault-0 --timeout=180s

# Vault Secrets Operator: CRDs plus controller. Pin a version with --version <VERSION>
# once you have read its release notes; the VSO docs example pinned 1.6.0 at the time
# of writing. VSO 0.8.0+ Helm charts update the CRDs on helm upgrade.
helm search repo hashicorp/vault-secrets-operator --versions | head -n 5
helm install vault-secrets-operator hashicorp/vault-secrets-operator \
  --namespace vault-secrets-operator \
  --create-namespace
kubectl --namespace vault-secrets-operator get pods -w
```

Wait until the operator pod reports `Running` and `1/1` ready, then press Ctrl+C. Check
that the custom resource definitions exist:

```bash
kubectl get crd vaultconnections.secrets.hashicorp.com vaultauths.secrets.hashicorp.com \
  vaultstaticsecrets.secrets.hashicorp.com vaultdynamicsecrets.secrets.hashicorp.com \
  vaultpkisecrets.secrets.hashicorp.com
```

## Step 3 — port-forward Vault, export CLI settings, enable Kubernetes auth

```bash
# Terminal 2 — keep the tunnel open while you work.
kubectl --namespace vault port-forward service/vault 8200:8200
```

```bash
# Terminal 3 — from integrations/vault-secrets-operator/examples/basic.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"    # dev root token configured by server.dev.devRootToken

vault auth enable kubernetes
vault write auth/kubernetes/config \
  kubernetes_host="https://kubernetes.default.svc:443"
```

`VAULT_ADDR` here is only for your `vault` CLI through the tunnel. The operator reaches
Vault at the in-cluster service address `http://vault.vault.svc:8200`, which Step 5 puts
into the `VaultConnection`.

## Step 4 — policy, role, KV secret and the lab PKI mount

```bash
# The ServiceAccount the VaultAuth impersonates (and the role binds).
kubectl --namespace "$K8S_NS" create serviceaccount app

vault policy write app-secrets ../../policies/app-secrets.hcl

# token_num_uses=0: the operator's client cache renews tokens; a use limit would break it.
vault write auth/kubernetes/role/app \
  bound_service_account_names="app" \
  bound_service_account_namespaces="$K8S_NS" \
  token_policies="app-secrets" \
  token_ttl="20m" \
  token_max_ttl="1h" \
  token_num_uses=0

vault kv put secret/app/config \
  username="app" \
  password="changeme" \
  endpoint="https://api.internal.example"

# Lab-only PKI: enable pki_int directly as a self-signed root so VaultPKISecret has a
# mount to issue from. Explicit lease TTLs on the mount and the role.
vault secrets enable -path=pki_int pki
vault secrets tune -default-lease-ttl=24h -max-lease-ttl=72h pki_int
vault write -field=certificate pki_int/root/generate/internal \
  common_name="example.internal Lab Root" ttl=72h > /dev/null
vault write pki_int/roles/web-role \
  allowed_domains="example.internal" \
  allow_subdomains=true \
  ttl="24h" \
  max_ttl="72h"
```

## Step 5 — apply the VSO custom resources

```bash
for f in vaultconnection vaultauth vaultstaticsecret vaultpkisecret; do
  sed -e "s#<K8S_NS>#$K8S_NS#g" \
      -e "s#https://<VAULT_ADDR>#http://vault.vault.svc:8200#g" \
      "../../config/$f.yaml" | kubectl apply -f -
done

kubectl --namespace "$K8S_NS" wait --for=condition=Ready vaultstaticsecret/app-config --timeout=120s
kubectl --namespace "$K8S_NS" wait --for=condition=Ready vaultpkisecret/web-tls --timeout=120s
```

Two substitutions happen in that loop: the namespace placeholder, and the Vault address
(`https://<VAULT_ADDR>` in the checked-in manifest becomes the plain-HTTP in-cluster
service for this lab only).

## Step 6 — inspect conditions and destination Secret key names

```bash
kubectl --namespace "$K8S_NS" get vaultconnections,vaultauths,vaultstaticsecrets,vaultdynamicsecrets,vaultpkisecrets
```

Expected: `vault/vault` with HEALTHY/READY `True`, `vaultauth/app-kubernetes` with READY
`True`, `vaultstaticsecret/app-config` with SYNCED/READY `True`, and
`vaultpkisecret/web-tls` with SYNCED/READY `True`.

```bash
# Destination Secrets: type and KEY NAMES only. Never print the values.
kubectl --namespace "$K8S_NS" get secret app-secret \
  -o jsonpath='{.metadata.name}{" type="}{.type}{" keys="}{range $k, $v := .data}{$k}{" "}{end}{"\n"}'
kubectl --namespace "$K8S_NS" get secret web-tls \
  -o jsonpath='{.metadata.name}{" type="}{.type}{" keys="}{range $k, $v := .data}{$k}{" "}{end}{"\n"}'
```

Expected: `app-secret` of type `Opaque` with the keys stored in Vault (`username`,
`password`, `endpoint`), and `web-tls` of type `kubernetes.io/tls` with `tls.crt` and
`tls.key`.

Dynamic credentials are optional here: `config/vaultdynamicsecret.yaml` points at
`database/creds/app`, which needs the database secrets engine, a connection and the role
`app` ([`../../../../secrets/database/README.md`](../../../../secrets/database/README.md)). Apply
it only when those exist, or the object stays not-ready and keeps retrying:

```bash
# Optional — only with a configured database secrets engine and role `app`.
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/vaultdynamicsecret.yaml | kubectl apply -f -
```

## Step 7 — verify

```bash
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only and prints no secret values. It checks
the Vault side (policy paths, the `app` role bindings and TTLs, KV metadata, the `pki_int`
role settings, optionally the `database` role) and the cluster side: the operator pod, the
`Ready`/`SecretSynced`/`Healthy` conditions of every VSO custom resource in the namespace,
and the type plus key names of the destination Secrets.

## Step 8 — rotate, revoke and tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md): rotating the KV secret and
destroying old versions, forcing a PKI re-issue and revoking a certificate, rotating the
database lease, rewriting the role and policy, revoking Kubernetes-auth tokens by
accessor, removing the custom resources and Helm releases and deleting the local cluster.

## What just happened (why it is designed this way)

- **Declarative, not annotated.** Each secret is an object with a status: VSO reconciles
  `VaultStaticSecret`, `VaultDynamicSecret` and `VaultPKISecret` into Kubernetes Secrets
  and reports `Ready`, `SecretSynced` and `Healthy` conditions you can query.
- **Connection and auth are separate objects.** `VaultConnection` pins the Vault address
  with certificate verification on; `VaultAuth` picks the auth method and the service
  account the operator impersonates. Reuse one connection for many auth methods.
- **Kubernetes auth binds one namespace and one service account.** The role accepts only
  tokens requested for service account `app` in `$K8S_NS`.
- **Explicit TTLs everywhere.** Role tokens `20m`/`1h`, KV mount and PKI role TTLs set in
  Step 4, certificate `ttl: "24h"`, lease renewal at 80% of the dynamic credential TTL.
- **One narrow read-mostly policy.** `app-secrets` reads one KV v2 secret, one metadata
  listing, one database role and issues from one PKI role. No wildcards, no write on KV,
  no signing outside `pki_int/issue/web-role`.
- **Drift is detected.** `hmacSecretData: true` stores an HMAC of the data in annotations,
  so hand edits to `app-secret` are reverted on the next sync; `refreshAfter: "60s"` bounds
  how stale the Secret can be.
- **Certificates land in a TLS Secret.** With `destination.type: kubernetes.io/tls`,
  `web-tls` gets `tls.key` and `tls.crt` (certificate plus CA chain), ready for Ingress or
  a TLS server.
