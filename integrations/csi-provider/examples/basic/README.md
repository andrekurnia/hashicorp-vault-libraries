# Secrets Store CSI provider basics — mount Vault secrets as files with no sidecar

This walkthrough runs a dev-mode Vault server, the Secrets Store CSI Driver and the
`hashicorp/vault-csi-provider` inside a local Kubernetes cluster (kind or minikube), then
mounts a Vault KV v2 secret into a pod as read-only files. The Vault server comes from
`server.dev.enabled=true` in the Vault Helm chart: it is an **in-memory dev server for
local development only** — unsealed, with a fixed dev root token, and it loses everything
on restart. Read [`../../README.md`](../../README.md) before adapting any of this to a
real cluster.

You will:

1. create a local cluster and one namespace (`vault-lab`),
2. install the Secrets Store CSI Driver (with Secret syncing enabled),
3. install Vault in dev mode together with the Vault CSI provider (one Helm release),
4. port-forward Vault to your workstation and configure Kubernetes auth, policy and role,
5. store the KV v2 config secret,
6. apply the ServiceAccount, the `SecretProviderClass` and the Deployment,
7. inspect the mounted file names and the synced Kubernetes Secret key names,
8. run `verify.sh` and then the rotation/revocation runbook.

## Prerequisites

- A local Kubernetes cluster: kind (Docker) or minikube, about 2 CPUs and 2.5 GiB RAM free
- Kubernetes 1.30+ (the Secrets Store CSI Driver chart 1.6.x declares `kubeVersion >=1.30.0-0`;
  use an older chart release for older clusters) and Helm 3
- `kubectl` pointed at that cluster (`kubectl cluster-info`) and `vault` CLI 1.15+
- Vault Helm chart 0.10.0 or later (the first chart with `csi.enabled`)
- Local port `8200` free for `kubectl port-forward`
- Network access to pull the Vault Helm chart, the Secrets Store CSI Driver chart and the
  images `hashicorp/vault`, `hashicorp/vault-csi-provider`, the CSI driver images and
  `busybox:1.36`
- Run every command from `integrations/csi-provider/examples/basic`

## Step 1 — create the cluster and the namespace

```bash
# kind (or run `minikube start --profile vault-lab` instead and skip the kind line)
kind create cluster --name vault-lab
kubectl cluster-info

export K8S_NS="vault-lab"
kubectl create namespace "$K8S_NS"
```

`$K8S_NS` holds the Vault server, the CSI provider DaemonSet, the
SecretProviderClass and the app. The Secrets Store CSI Driver itself is installed into
`kube-system`.

## Step 2 — install the Secrets Store CSI Driver

The Vault CSI provider is a plugin for the Secrets Store CSI Driver; the driver is a
separate project and must be installed first. `syncSecret.enabled=true` grants the driver
RBAC to create the Kubernetes Secret named in `secretObjects`.

```bash
helm repo add secrets-store-csi-driver https://kubernetes-sigs.github.io/secrets-store-csi-driver/charts
helm repo update secrets-store-csi-driver
helm install csi-secrets-store secrets-store-csi-driver/secrets-store-csi-driver \
  --namespace kube-system \
  --set syncSecret.enabled=true \
  --set enableSecretRotation=true \
  --set rotationPollInterval=2m

kubectl --namespace kube-system rollout status daemonset/csi-secrets-store-secrets-store-csi-driver
```

The driver DaemonSet pod on kind/minikube must be `Running` and `1/1` ready before pods
that use a CSI secrets volume can start:

```bash
kubectl --namespace kube-system get pods -l app=secrets-store-csi-driver
```

`enableSecretRotation=true` turns on the driver's alpha secret rotation loop with a 2
minute poll. It is optional for the lab; the provider and the driver both work without it,
and the runbook in [`../../rotate-revoke.md`](../../rotate-revoke.md) still restarts pods
when a rotation must be guaranteed.

## Step 3 — install Vault (dev mode) and the Vault CSI provider

```bash
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp

# IN-MEMORY, LOCAL DEVELOPMENT ONLY: dev-mode Vault server plus the CSI provider.
# - injector.enabled=false keeps this lab focused on the CSI provider.
# - csi.enabled=true installs the vault-csi-provider DaemonSet (with its Vault Agent
#   cache sidecar), its RBAC and the SecretProviderClass CRD.
helm install vault hashicorp/vault \
  --namespace "$K8S_NS" \
  --set "server.dev.enabled=true" \
  --set "injector.enabled=false" \
  --set "csi.enabled=true"

kubectl --namespace "$K8S_NS" wait --for=condition=Ready pod/vault-0 --timeout=240s
kubectl --namespace "$K8S_NS" rollout status daemonset/vault-csi-provider --timeout=240s
```

With no `global.externalVaultAddr` set, the chart points the provider at the in-cluster
Vault service (`http://vault.vault-lab.svc:8200` here, because the chart's default
`global.tlsDisable=true` makes the scheme plain HTTP). The provider pod runs two
containers: `vault-csi-provider` and a Vault Agent sidecar that caches tokens and dynamic
leases on the node. Confirm both are up:

```bash
kubectl --namespace "$K8S_NS" get pods -l app.kubernetes.io/name=vault-csi-provider
```

## Step 4 — port-forward Vault, export CLI settings, enable Kubernetes auth

```bash
# Terminal 2 — keep the tunnel open while you work.
kubectl --namespace "$K8S_NS" port-forward service/vault 8200:8200
```

```bash
# Terminal 3 — from integrations/csi-provider/examples/basic.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"    # dev root token configured by server.dev.devRootToken

vault auth enable kubernetes
vault write auth/kubernetes/config \
  kubernetes_host="https://kubernetes.default.svc:443"
```

`VAULT_ADDR` here is only for your `vault` CLI through the tunnel. The provider reaches
Vault through the in-cluster service; the SecretProviderClass deliberately does not set a
per-class `vaultAddress` (that would bypass the Agent cache).

## Step 5 — policy, role and the KV v2 config secret

```bash
vault policy write app-secrets ../../policies/app-secrets.hcl

# token_num_uses=0: each pod mount logs in for itself and the Agent cache renews tokens;
# a use limit would break renewal.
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
```

The role accepts only tokens requested for service account `app` in `$K8S_NS`. The
policy grants read on `secret/data/app/config` (plus the metadata path), and read/create
only on the optional `database/creds/app` and `pki_int/issue/web-role` endpoints.

## Step 6 — apply the ServiceAccount, SecretProviderClass and Deployment

```bash
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/serviceaccount.yaml | kubectl apply -f -
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/secretproviderclass.yaml | kubectl apply -f -
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/deployment.yaml | kubectl apply -f -

kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s
```

The Deployment references the class by name in `volumeAttributes.secretProviderClass`, and
its pod template carries the label `secrets-store.csi.k8s.io/used: "true"` that the driver
requires before it will sync `secretObjects` into a Kubernetes Secret.

The checked-in class requests two KV keys (`app-config` for `username`, `app-endpoint` for
`endpoint`) and syncs both into the Opaque Secret `app-config-sync`. Optional objects for
dynamic database credentials (`database/creds/app`) and a PKI certificate
(`pki_int/issue/web-role`, `method: "PUT"` with `secretArgs`) are included as comments in
[`../../config/secretproviderclass.yaml`](../../config/secretproviderclass.yaml); enable
them only when those engines exist, otherwise the pod stays in `ContainerCreating` while
the provider retries.

## Step 7 — inspect the mount and the synced Secret (names only)

```bash
kubectl --namespace "$K8S_NS" get secretproviderclass vault-app
kubectl --namespace "$K8S_NS" get pods -l app=app

POD="$(kubectl --namespace "$K8S_NS" get pod -l app=app -o jsonpath='{.items[0].metadata.name}')"

# File NAMES and permissions only. Never cat these files into a terminal you record or share.
kubectl --namespace "$K8S_NS" exec "$POD" -c app -- ls -l /mnt/secrets-store

# Key NAMES only, from the synced Kubernetes Secret.
kubectl --namespace "$K8S_NS" get secret app-config-sync \
  -o jsonpath='{.metadata.name}{" type="}{.type}{" keys="}{range $k, $v := .data}{$k}{" "}{end}{"\n"}'
```

Expected: `/mnt/secrets-store` contains `app-config` and `app-endpoint` with mode `-rw-------`
(0600 from `filePermission`), and `app-config-sync` is of type `Opaque` with the keys
`username` and `endpoint`. The pod only reaches `Running` after the provider has written
both files, so a pod that never starts is a mounting problem — see the troubleshooting
table in [`../../README.md`](../../README.md).

## Step 8 — verify

```bash
bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only and prints no secret values. It checks
the Vault side (policy paths, the `app` role bindings and TTLs, KV metadata) and the
cluster side: the `CSIDriver` object, the driver pods, the `vault-csi-provider` pods, the
SecretProviderClass configuration (object names, paths and keys), the Deployment's CSI
volume wiring and the type plus key names of `app-config-sync`. It never runs `kubectl
exec` and never reads a mounted file.

## Step 9 — rotate, revoke and tear down

Follow [`../../rotate-revoke.md`](../../rotate-revoke.md): remounting after a KV change,
revoking database leases or PKI certificates, rewriting the Kubernetes auth role and the
policy, revoking Kubernetes-auth tokens by accessor, rotating the Vault address or CA,
removing the Kubernetes objects and both Helm releases, and deleting the local cluster.

## Using an external Vault instead of the in-cluster dev server

[`../../config/csi-values.yaml`](../../config/csi-values.yaml) installs only the CSI
provider (no server, no injector) against a Vault you already run: put the real URL in
`global.externalVaultAddr` and install with
`helm install vault-csi hashicorp/vault --namespace "$K8S_NS" -f ../../config/csi-values.yaml`.
Everything from Step 4 onward stays the same except that Kubernetes auth is configured on
that external Vault, and the provider verifies Vault's TLS certificate (mount your CA
bundle and keep `vaultSkipTLSVerify` false).

## What just happened (why it is designed this way)

- **No sidecar in the application pod.** The provider runs as a DaemonSet on the nodes and
  is called by the CSI driver; the application pod only declares a `csi` volume. The
  secret is in memory-backed volume storage, not in an environment variable or an
  annotation.
- **The pod's own identity is the Vault identity.** Vault Kubernetes auth binds service
  account `app` in `$K8S_NS`; the provider presents that pod's service account
  token, so each workload authenticates as itself.
- **The pod waits for its secrets.** Secrets are fetched during `ContainerCreation`; a
  failed mount leaves the pod in `ContainerCreating` instead of starting it without
  configuration.
- **Two delivery paths, one source.** Files under `/mnt/secrets-store` serve file-reading
  apps; the optional `secretObjects` sync exposes the same objects as a Kubernetes Secret
  for `envFrom` or `secretKeyRef`. Only keys listed in `secretObjects.data` are copied.
- **Least privilege per object.** Each object names one Vault path and one key; the
  `app-secrets` policy allows only those paths. The provider cannot fetch anything the
  class does not ask for.
- **Explicit TTLs.** Role tokens `20m`/`1h`, a `60s`-range secret version change only lands
  after a remount or a rotation poll, and dynamic leases (if you enable them) are bounded
  by the database or PKI role TTLs set in Vault.
- **TLS verification stays on.** The lab skips TLS only because the dev server speaks
  plain HTTP inside the cluster; production classes use an `https://` address with a CA
  path or the chart's TLS settings.
