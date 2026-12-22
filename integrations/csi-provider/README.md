# Secrets Store CSI provider — mount Vault secrets into pods as CSI volumes

Edition: Vault OSS (all examples are OSS-only)
Minimum versions: Kubernetes 1.30+ for the Secrets Store CSI Driver chart 1.6.x used here (older driver releases support older clusters back to 1.16), Vault Helm chart 0.10.0+ for `csi.enabled`, Vault 1.15+, provider 1.8.0+ only if you use the AWS `auth` parameter

The Vault provider for the Secrets Store CSI Driver (`hashicorp/vault-csi-provider`) lets a
pod mount Vault secrets as read-only files in its filesystem, with **no sidecar in the
application pod**. The Secrets Store CSI Driver — a separate Kubernetes project — runs on
every node and calls the Vault provider when a pod that references a `SecretProviderClass`
starts. The provider logs in to Vault as the pod's own service account, fetches the
requested objects and the driver mounts them under a directory you choose, optionally
mirroring selected objects into an ordinary Kubernetes `Secret`.

## What it is

Three pieces work together:

| Component | Installed by | Role |
| --- | --- | --- |
| Secrets Store CSI Driver | `secrets-store-csi-driver` Helm chart (namespace `kube-system`) | Node DaemonSet + `SecretProviderClass` CRD. Calls the provider during `ContainerCreation`, mounts the files, syncs `secretObjects`. |
| Vault CSI provider | Vault Helm chart with `csi.enabled=true` | Node DaemonSet (`vault-csi-provider`) with a Vault Agent cache sidecar. Talks to Vault, logs in with the pod's service account, renders objects to files. |
| `SecretProviderClass` | You (namespace-scoped object) | Declares provider `vault`, the Kubernetes auth role, the objects to fetch and optional synced Secrets. |

Fields used in [`config/secretproviderclass.yaml`](config/secretproviderclass.yaml):

| Field | Meaning here |
| --- | --- |
| `spec.provider` | Always `vault` for this provider. |
| `spec.parameters.roleName` | Vault Kubernetes auth role (`app`) the pod's service account logs in with. |
| `spec.parameters.vaultKubernetesMountPath` | Kubernetes auth mount path (`kubernetes`). Mutually exclusive with the `vaultAuthMountPath` alias. |
| `spec.parameters.objects` | YAML string; one entry per mounted file: `objectName` (alias and file name), `secretPath` (full API path, KV v2 includes `data/`), optional `secretKey`, `method` (`GET` default, `PUT`), `secretArgs`, `filePermission`, `encoding`. |
| `spec.parameters.filePermission` | Octal string, default `"0644"`; the class sets `"0600"`. |
| `spec.parameters.vaultAddress` | **Not set here.** The chart configures `VAULT_ADDR` for the provider; a per-class address bypasses the Agent cache. |
| `spec.parameters.vaultCACertPath`, `vaultTLSServerName`, `vaultSkipTLSVerify` | TLS options for the provider → Vault connection; keep verification on. |
| `spec.secretObjects` | Optional: mirror named objects into a Kubernetes `Secret` (`secretName`, `type`, `data[].key`, `data[].objectName`). |

Files in this folder:

| File | Purpose |
| --- | --- |
| [`policies/app-secrets.hcl`](policies/app-secrets.hcl) | Policy for the Kubernetes auth role `app`: KV v2 read and metadata, optional `database/creds/app` read, optional `pki_int/issue/web-role` issue. |
| [`config/secretproviderclass.yaml`](config/secretproviderclass.yaml) | `SecretProviderClass` `vault-app`: two KV keys as files, optional database/PKI objects (commented), `secretObjects` sync. |
| [`config/deployment.yaml`](config/deployment.yaml) | Deployment that mounts the CSI volume read-only at `/mnt/secrets-store` with the `secrets-store.csi.k8s.io/used` label. |
| [`config/serviceaccount.yaml`](config/serviceaccount.yaml) | ServiceAccount `app`, the identity the Vault role binds. |
| [`config/csi-values.yaml`](config/csi-values.yaml) | Vault Helm values: CSI provider only, pointed at an external Vault via `global.externalVaultAddr`. |
| [`examples/basic/README.md`](examples/basic/README.md) | Runnable walkthrough on a local kind/minikube cluster. |
| [`verify.sh`](verify.sh) | Read-only checks; never prints secret values. |
| [`rotate-revoke.md`](rotate-revoke.md) | Rotation and revocation runbook. |

## When to use it / When NOT to use it

Use the Vault CSI provider when:

- applications already read configuration from files and you want Vault secrets at a path
  like `/mnt/secrets-store/app-config` without a sidecar or a restart wrapper,
- you want the pod to stay in `ContainerCreating` until its secrets are available, rather
  than start and fail open,
- you occasionally need a synced Kubernetes `Secret` for `envFrom`/`secretKeyRef` in
  addition to files (`secretObjects`),
- a platform team owns the node-level provider and application teams only write a
  `SecretProviderClass` and a volume.

Do not use it when:

- you need Vault secrets rendered with Go templates (custom formats, `pkiCert`,
  `pem_bundle` reshaping) — the provider writes values, not templates; use the injector
  ([`../agent-injector/README.md`](../agent-injector/README.md)) or Vault Agent
  ([`../vault-agent/README.md`](../vault-agent/README.md)),
- you want Kubernetes-native, status-reporting objects that automatically roll workloads on
  change and keep Secrets in sync continuously — use the operator
  ([`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md)),
- the cluster cannot run the Secrets Store CSI Driver DaemonSet (it needs privileged node
  plugins and the TokenRequest API), or your Kubernetes version predates the driver chart
  you can deploy,
- you cannot install the Vault provider's node DaemonSet with its Vault Agent sidecar.

## How it works

### Components and request flow

1. You install the Secrets Store CSI Driver (its DaemonSet and the `SecretProviderClass`
   CRD) and the Vault provider (Vault Helm chart, `csi.enabled=true`). Helm installs the
   provider as the DaemonSet `vault-csi-provider` with **two containers**: the provider and
   a Vault Agent sidecar that caches tokens and dynamic leases for pods on that node.
2. A pod mounts a CSI volume with `driver: secrets-store.csi.k8s.io` and
   `volumeAttributes.secretProviderClass: <class name>`. The driver records the request
   against the pod's service account and calls the Vault provider.
3. The provider reads the `SecretProviderClass` and logs in to Vault using the **pod's**
   service account token (Kubernetes auth by default; JWT and AWS auth are also supported)
   with `roleName`. It does not use its own identity.
4. The provider fetches each object listed in `parameters.objects`. KV v2 paths include the
   API segment: `secret/data/app/config`. `secretKey` extracts one key; without it the whole
   JSON response is written to the file. A `secretKey` that the response does not contain
   fails the mount with a "secret key not found" style error.
5. The driver writes the files into the CSI volume and the kubelet mounts it read-only.
   Secrets are populated during `ContainerCreation`; pods are blocked from starting until
   the secrets have been read from Vault and written to the volume.
6. If `secretObjects` is set and the driver was installed with `syncSecret.enabled=true`,
   the driver also creates/updates a Kubernetes `Secret` from the named objects. The pod
   must carry the label `secrets-store.csi.k8s.io/used: "true"` for the sync to happen.

### API version note

The provider's overview page shows `apiVersion: secrets-store.csi.x-k8s.io/v1alpha1`. The
Secrets Store CSI Driver serves `secrets-store.csi.x-k8s.io/v1` for `SecretProviderClass`
from v1.1.x on and reads the same `spec.provider`, `spec.parameters` and
`spec.secretObjects` fields; the files in this folder use `v1`. Confirm the version your
driver serves with `kubectl api-resources --api-group=secrets-store.csi.x-k8s.io`.

### Installing

```bash
# 1) The Secrets Store CSI Driver (separate chart, kube-system).
helm repo add secrets-store-csi-driver https://kubernetes-sigs.github.io/secrets-store-csi-driver/charts
helm repo update secrets-store-csi-driver
helm install csi-secrets-store secrets-store-csi-driver/secrets-store-csi-driver \
  --namespace kube-system \
  --set syncSecret.enabled=true \
  --set enableSecretRotation=true \
  --set rotationPollInterval=2m

# 2) The Vault CSI provider, pointed at an external Vault (chart values in config/csi-values.yaml).
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp
helm install vault-csi hashicorp/vault --namespace <K8S_NS> -f config/csi-values.yaml
```

`syncSecret.enabled=true` grants the driver RBAC to create the Kubernetes Secrets named in
`secretObjects`; leave it off if you only mount files, and remove `secretObjects` from the
class. `enableSecretRotation=true` turns on the driver's alpha rotation loop (polled every
`rotationPollInterval`); how quickly a rotated value reaches a mounted file depends on the
driver and provider versions, so the runbook always restarts pods where a guarantee
matters.

Vault Helm chart values that matter here (verified against the chart templates):

- `csi.enabled` installs the provider DaemonSet, its ServiceAccount/RBAC, the agent
  ConfigMap and the `SecretProviderClass` CRD. Chart 0.10.0+ is required.
- `global.externalVaultAddr` sets the provider's `VAULT_ADDR` **and** disables the Vault
  server deployment in that release; combine it with `server.enabled=false` and
  `injector.enabled=false` for a provider-only install. Leave it unset to use the
  in-cluster Vault service: the chart points the provider at
  `<scheme>://<fullname>.<namespace>.svc:<port>` (release named `vault` in namespace
  `vault-lab` gives `http://vault.vault-lab.svc:8200`, because `global.tlsDisable=true` is
  the chart default and makes the scheme plain HTTP).
- `csi.agent.enabled` (default `true`) runs the Vault Agent cache sidecar in the provider
  pod. Dynamic lease caching and renewal are performed by that Agent; if the Agent container
  restarts it cannot renew tokens created before the restart, and their leases are revoked
  when they expire.
- `csi.image` / `csi.agent.image` pin the provider and sidecar images; `csi.logLevel` and
  `csi.extraArgs` tune logging and documented provider flags.

### Writing objects

- **KV v2.** `secretPath: "secret/data/app/config"` returns the current version; append
  `?version=N` to pin a version. `secretKey` picks one key (`username`), omit it to write
  the whole response JSON.
- **Dynamic credentials.** `secretPath: "database/creds/app"` without `secretKey` writes the
  whole response (`username`, `password`, ...). Each fetch that Vault serves creates a
  lease; the Agent cache may hand a still-valid lease to pods on the same node.
- **PKI and other write endpoints.** Use `method: "PUT"` with `secretArgs`; the map is sent
  as the request body, for example `common_name: "web.example.internal"` and `ttl: "24h"`
  to `secretPath: "pki_int/issue/web-role"`.
- **Permissions and encoding.** `filePermission` is an octal string (`"0600"` here);
  `encoding` may be `utf-8` (default), `hex` or `base64`.

### External Vault and TLS

With `global.externalVaultAddr: "https://<VAULT_ADDR>"` the provider verifies Vault's TLS
certificate. Mount the CA bundle into the provider pods and pass it through the class
(`vaultCACertPath`) or the chart's TLS values; keep `vaultSkipTLSVerify` unset or `"false"`.
The lab uses plain HTTP only because the in-cluster dev server speaks HTTP inside the
cluster.

## Prerequisites

- Kubernetes 1.30+ for the driver chart 1.6.x (kind or minikube locally), `kubectl`, Helm 3.
- Vault Helm chart 0.10.0+ and `vault` CLI 1.15+.
- The Secrets Store CSI Driver installed cluster-wide with `syncSecret.enabled=true` if you
  use `secretObjects`.
- Vault running with Kubernetes auth enabled and configured, and a Kubernetes auth role
  bound to service account `app` in the pod namespace with explicit TTLs.
- A ServiceAccount per workload (dedicated accounts are strongly recommended: pods sharing
  an account share its Vault role).
- For optional dynamic objects: the database secrets engine and role
  ([`../../secrets/database/README.md`](../../secrets/database/README.md)); for certificates:
  a PKI mount and role ([`../../secrets/pki/README.md`](../../secrets/pki/README.md)).
- For the walkthrough: `bash`, `sed`, `kubectl`, Helm, `vault` CLI and a free local port
  `8200`.

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). In short:

1. `kind create cluster --name vault-lab`, export `K8S_NS="vault-lab"`, create the
   namespace.
2. Install the Secrets Store CSI Driver into `kube-system` with `syncSecret.enabled=true`,
   `enableSecretRotation=true` and `rotationPollInterval=2m`; wait for its DaemonSet.
3. `helm install vault hashicorp/vault --namespace "$K8S_NS" --set "server.dev.enabled=true" --set "injector.enabled=false" --set "csi.enabled=true"`
   (in-memory dev server, local development only, plus the provider DaemonSet).
4. `kubectl --namespace "$K8S_NS" port-forward service/vault 8200:8200`, export
   `VAULT_ADDR` and `VAULT_TOKEN`, then `vault auth enable kubernetes` and
   `vault write auth/kubernetes/config kubernetes_host="https://kubernetes.default.svc:443"`.
5. `vault policy write app-secrets ../../policies/app-secrets.hcl`,
   `vault write auth/kubernetes/role/app ... token_ttl="20m" token_max_ttl="1h" token_num_uses=0`,
   `vault kv put secret/app/config ...`.
6. Apply `serviceaccount.yaml`, `secretproviderclass.yaml` and `deployment.yaml` from
   [`config/`](config/) with `<K8S_NS>` substituted; wait for the Deployment rollout.
7. Inspect file **names** under `/mnt/secrets-store` and the **key names** of the synced
   Secret `app-config-sync`.
8. `bash ../../verify.sh`, then [`rotate-revoke.md`](rotate-revoke.md).

## Verification

[`verify.sh`](verify.sh) is read-only and prints no secret values:

- Vault: status fields; the `app-secrets` policy paths and capabilities; the
  `auth/kubernetes/role/app` bindings and TTLs; KV metadata for `secret/app/config`;
  optionally the `database/roles/app` and `pki_int/roles/web-role` settings.
- Kubernetes: the `CSIDriver` object, the driver pods, the `vault-csi-provider` pods, the
  `vault-app` SecretProviderClass configuration (provider, `roleName`, objects YAML, synced
  secret names and keys), the Deployment's CSI volume wiring, app pod readiness, and the
  type plus **key names** of `app-config-sync` (never its values). It never runs `kubectl
  exec` and never reads a mounted file.

```bash
export VAULT_ADDR="<VAULT_ADDR>"
export VAULT_TOKEN="<OPERATOR_TOKEN>"
export K8S_NS="<K8S_NS>"
bash verify.sh
```

## Rotation and revocation

[`rotate-revoke.md`](rotate-revoke.md) is the runbook. Summary:

| Object | Rotate | Revoke / remove |
| --- | --- | --- |
| Mounted files and synced Secret | `vault kv put secret/app/config ...`, then `kubectl rollout restart deployment/app` (a fresh login and mount). | Delete the pod; `vault kv destroy -versions=<VERSION> secret/app/config`; delete the class and Deployment to stop mounting. |
| Dynamic database credentials (`db-creds` object) | `vault lease revoke -prefix database/creds/app`, then restart the Deployment. | Leases end at `default_ttl`/`max_ttl` of the database role, or revoke explicitly. |
| Issued certificate (`web-cert` object) | Restart the Deployment to issue a new certificate from `pki_int/issue/web-role`. | `vault write pki_int/revoke serial_number="<SERIAL_NUMBER>"`. |
| Kubernetes auth role, policy | Re-run `vault write auth/kubernetes/role/app ...` / `vault policy write app-secrets ...`, then restart the Deployment. | `vault delete auth/kubernetes/role/app`, then `vault token revoke -accessor "<ACCESSOR>"` or `vault token revoke -prefix auth/kubernetes/login`. |
| Vault address / CA / provider images | Edit [`config/csi-values.yaml`](config/csi-values.yaml) and `helm upgrade`; restart `daemonset/vault-csi-provider` if only mounted TLS files changed. | `helm uninstall vault-csi --namespace <K8S_NS>`. |
| Dev root token | Uninstall the Helm release (in-memory server is discarded). | Real clusters: [`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md). |

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Pod stuck in `ContainerCreating`; `describe pod` shows a mount error | Provider cannot log in or fetch an object: wrong `roleName`, missing ServiceAccount, Vault unreachable, or a path/engine that does not exist | Read the event text; in the lab set the provider to debug (`--set "csi.logLevel=debug"` on the Vault release) and check `kubectl logs -l app.kubernetes.io/name=vault-csi-provider -c vault-csi-provider`. |
| `permission denied` reading `secret/data/...` in the provider logs | Policy does not allow the path, or KV v2 path lacks the `data/` segment | Grant `read` on `secret/data/<path>` and `secret/metadata/<path>`; write the object's `secretPath` as `secret/data/...`. |
| `objectName`/`secretKey` error: key not found | The secret has no such key, or the version pinned with `?version=N` does not contain it | Check `vault kv get secret/app/config` in your own terminal; align `secretKey` or drop the `?version=` pin. |
| Login fails with `invalid role name` or service account not bound | Role binds a different name or namespace than the pod's ServiceAccount | Role needs `bound_service_account_names="app"` and `bound_service_account_namespaces="$K8S_NS"`; check `kubectl get pod -o jsonpath='{.spec.serviceAccountName}'`. |
| `x509: certificate signed by unknown authority` | Provider does not trust Vault's CA | Install the CA bundle into the provider pods and set `vaultCACertPath` (or use the chart TLS values); do not set `vaultSkipTLSVerify`. |
| Synced Kubernetes Secret never appears | Driver installed without `syncSecret.enabled=true`, pod lacks the `secrets-store.csi.k8s.io/used: "true"` label, or `secretObjects` names an `objectName` that is not in `objects` | Reinstall/upgrade the driver chart with `syncSecret.enabled=true`; add the label; make the names match exactly. |
| `SecretProviderClass` rejected: `no matches for kind` | Secrets Store CSI Driver (and its CRDs) not installed, or the apiVersion does not match the driver | Install the driver chart first; check `kubectl api-resources --api-group=secrets-store.csi.k8s.io`. |
| Rotated KV value not visible in the mounted file | Mounts are populated at pod start; rotation poll depends on driver/provider versions | `kubectl rollout restart deployment/app` and wait for the rollout. |
| Provider pod `CrashLoopBackOff` or logs `connection refused` | `global.externalVaultAddr` wrong or unreachable from the node, or Vault dev server not ready | Check the chart values and `kubectl get pods` for the Vault server; test DNS/port from a debug pod. |
| Agent sidecar restarted and dynamic credentials stop renewing | The new Agent cannot renew tokens created before its restart; expired leases are revoked | Restart the application pods to remount and get fresh leases; keep the provider pod stable. |

## Security notes

- **Least-privilege policy.** `app-secrets` grants only `read` on one KV v2 secret, its
  metadata and directory listing, plus `read` on one database role and `create`/`update` on
  one PKI issue endpoint. Remove the optional blocks if the class does not request them,
  and give each workload its own policy, role and ServiceAccount.
- **One identity per workload.** The provider authenticates as the pod's service account;
  pods that share a service account share its Vault role. Never bind a broad role to the
  `default` service account.
- **The class is a boundary, not a grant.** The class lists paths the provider may fetch,
  but Vault enforces the policy. Keep both narrow, and restrict who may create or edit
  `SecretProviderClass` objects and pods that mount arbitrary classes (Kubernetes RBAC).
- **Files stay on the node, readable to the container.** Files are mode `0600` via
  `filePermission`; anything running as the container user can read them, so treat the
  filesystem like the secret. Do not bake them into images or logs.
- **Synced Secrets are ordinary Kubernetes Secrets.** Anyone with `get secrets` in the
  namespace can read them; restrict RBAC and enable encryption at rest on the cluster. Omit
  `secretObjects` when files are enough.
- **Keep TLS verification on.** Use an `https://` Vault address with a CA path; never set
  `vaultSkipTLSVerify` outside a throwaway lab.
- **Explicit TTLs everywhere.** Role tokens `20m`/`1h`; dynamic objects are bounded by the
  database or PKI role TTLs; certificates are issued with a `ttl` below the role `max_ttl`.
- **Pin images and rotate deliberately.** Pin `csi.image.tag` and `csi.agent.image.tag` in
  [`config/csi-values.yaml`](config/csi-values.yaml), review chart and provider release
  notes before upgrading, and follow [`rotate-revoke.md`](rotate-revoke.md) when rotating
  values, roles or policies.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Checks: [`verify.sh`](verify.sh)
- Rotation and revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling integrations: [`../agent-injector/README.md`](../agent-injector/README.md),
  [`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md),
  [`../vault-agent/README.md`](../vault-agent/README.md),
  [`../terraform/README.md`](../terraform/README.md)
- Auth and secrets: [`../../auth/kubernetes/README.md`](../../auth/kubernetes/README.md),
  [`../../secrets/kv/README.md`](../../secrets/kv/README.md),
  [`../../secrets/database/README.md`](../../secrets/database/README.md),
  [`../../secrets/pki/README.md`](../../secrets/pki/README.md)
- Use cases: [`../../use-cases/mid/M1.4-csi-provider-volume-mounts.md`](../../use-cases/mid/M1.4-csi-provider-volume-mounts.md),
  [`../../use-cases/heavy/H1.6-zero-trust-k8s-multi-cluster.md`](../../use-cases/heavy/H1.6-zero-trust-k8s-multi-cluster.md)
