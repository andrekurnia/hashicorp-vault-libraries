# Vault Secrets Operator — Kubernetes-native syncing of KV, dynamic and PKI secrets

Edition: Vault OSS (all examples are OSS-only)
Minimum versions: Kubernetes 1.23+, Helm 3.7+ and Vault 1.15+ (the VSO installation docs state Kubernetes 1.23+ and Helm 3.7+; the API group `secrets.hashicorp.com/v1beta1` is what the checked-in manifests target)

The Vault Secrets Operator (VSO) is a Kubernetes operator that logs in to Vault on behalf
of your workloads and materialises Vault secrets as native Kubernetes `Secret` objects.
You declare what you want with custom resources — a `VaultConnection`, a `VaultAuth` and
one resource per secret — and the operator keeps the Kubernetes Secrets in sync, renews
or re-issues dynamic credentials before they expire, and reports status through
conditions on each object.

## What it is

VSO installs five custom resource definitions in the `secrets.hashicorp.com` API group
(version `v1beta1`) plus a controller Deployment. The core object types used in this
folder:

| Custom resource | File | Key fields used here |
| --- | --- | --- |
| `VaultConnection` | [`config/vaultconnection.yaml`](config/vaultconnection.yaml) | `address`, `skipTLSVerify: false`, optional `caCertSecretRef`, `tlsServerName`, `headers`, `timeout`. |
| `VaultAuth` | [`config/vaultauth.yaml`](config/vaultauth.yaml) | `vaultConnectionRef`, `method: kubernetes`, `mount: kubernetes`, `kubernetes.role: "app"`, `kubernetes.serviceAccount: "app"`. Other methods: `jwt`, `appRole`, `aws`, `gcp`. |
| `VaultStaticSecret` | [`config/vaultstaticsecret.yaml`](config/vaultstaticsecret.yaml) | `mount: secret`, `type: kv-v2`, `path: app/config`, `refreshAfter: "60s"`, `hmacSecretData: true`, `destination { name: app-secret, create: true }`, `rolloutRestartTargets`. |
| `VaultDynamicSecret` | [`config/vaultdynamicsecret.yaml`](config/vaultdynamicsecret.yaml) | `mount: database`, `path: creds/app`, `renewalPercent: 80`, `revoke: true`, `destination`, `rolloutRestartTargets`. |
| `VaultPKISecret` | [`config/vaultpkisecret.yaml`](config/vaultpkisecret.yaml) | `mount: pki_int`, `role: web-role`, `commonName`, `ttl: "24h"`, `format: pem`, `destination { name: web-tls, create: true, type: kubernetes.io/tls }`. |

Files in this folder:

| File | Purpose |
| --- | --- |
| [`policies/app-secrets.hcl`](policies/app-secrets.hcl) | Policy for the Kubernetes auth role `app`: KV v2 read, `database/creds/app` read, `pki_int/issue/web-role` create/update. |
| [`config/vaultconnection.yaml`](config/vaultconnection.yaml) | Connection to the Vault server with TLS verification on. |
| [`config/vaultauth.yaml`](config/vaultauth.yaml) | Kubernetes auth via a TokenRequest token for service account `app`. |
| [`config/vaultstaticsecret.yaml`](config/vaultstaticsecret.yaml) | Syncs KV v2 `secret/app/config` into Secret `app-secret`, with HMAC drift detection. |
| [`config/vaultdynamicsecret.yaml`](config/vaultdynamicsecret.yaml) | Leases `database/creds/app` into Secret `app-db-creds` and renews it. |
| [`config/vaultpkisecret.yaml`](config/vaultpkisecret.yaml) | Issues a certificate from `pki_int` role `web-role` into TLS Secret `web-tls`. |
| [`examples/basic/README.md`](examples/basic/README.md) | Runnable walkthrough on a local kind/minikube cluster. |
| [`verify.sh`](verify.sh) | Read-only checks; never prints secret values. |
| [`rotate-revoke.md`](rotate-revoke.md) | Rotation and revocation runbook. |

## When to use it / When NOT to use it

Use VSO when:

- workloads should consume ordinary Kubernetes `Secret` objects (environment variables,
  `secretKeyRef`, volumes) that stay in sync with Vault,
- you need Vault-issued PKI certificates in `kubernetes.io/tls` Secrets, or dynamic
  database credentials renewed before their lease expires,
- you want a declarative, status-reporting object per secret, with optional automatic
  rollout restarts (`rolloutRestartTargets`) when the data changes,
- you need drift detection: `hmacSecretData: true` lets the operator revert manual edits to
  the destination Secret.

Do not use VSO when:

- you want secrets rendered straight into the application's filesystem without creating
  Kubernetes Secrets — use the injector ([`../agent-injector/README.md`](../agent-injector/README.md))
  or the CSI provider ([`../csi-provider/README.md`](../csi-provider/README.md)),
- you cannot run a controller with cluster-wide RBAC and CRDs; the injector only needs its
  admission webhook,
- you need secrets outside Kubernetes ([`../vault-agent/README.md`](../vault-agent/README.md),
  [`../terraform/README.md`](../terraform/README.md)),
- the secret must never exist as a Kubernetes `Secret` object. VSO's job is to create one;
  if that is forbidden, mount via CSI or render with the injector instead.

## How it works

### Objects and reconciliation

1. **`VaultConnection`** holds the Vault address and TLS settings. `skipTLSVerify` defaults
   to `false`; with a private CA, reference a Kubernetes Secret through `caCertSecretRef`
   (mutually exclusive with a CA path) instead of turning verification off. Connection
   status is exposed as `Healthy` and `Ready` conditions.
2. **`VaultAuth`** says how to authenticate against that connection: `method` (`kubernetes`,
   `jwt`, `appRole`, `aws`, `gcp`), `mount` (the mount name, not `auth/...`) and the
   method block. For Kubernetes auth, the operator calls the Kubernetes TokenRequest API
   for `kubernetes.serviceAccount` in the `VaultAuth` namespace (`audiences` and
   `tokenExpirationSeconds`, default 600 and minimum 600, are optional) and logs in to
   Vault. `vaultAuthGlobalRef` and `allowedNamespaces` let one `VaultAuthGlobal` serve
   several namespaces.
3. **Secret resources** reference a `VaultAuth` through `vaultAuthRef`, name a `destination`
   (`name`, `create`, `overwrite`, `labels`, `annotations`, `type`) and are reconciled on
   every change plus their own refresh/renewal schedule. Each writes a Kubernetes `Secret`
   in its own namespace and exposes conditions `Ready`, `SecretSynced` and `Healthy`.

### VaultStaticSecret

- `mount` is the KV mount name (`secret`), `path` is `app/config` — never include the
  `data/` API segment. `type` is `kv-v2` or `kv-v1`; `version` (kv-v2 only) pins a version.
- `refreshAfter` (`30s`, `1m`, `24h`, ...) bounds staleness for non-leased KV data; with
  `syncConfig.instantUpdates` the operator also reacts to Vault update events.
- `hmacSecretData` defaults to `true`: the operator stores an HMAC of the secret data in
  annotations, detects manual edits to the destination Secret and rewrites it on the next
  sync. `destination.overwrite` controls whether an existing Secret is overwritten.
- `rolloutRestartTargets` restarts named `Deployment`, `DaemonSet`, `StatefulSet` or
  `argo.Rollout` objects in the same namespace when the synced data changes — the usual way
  to make pods pick up rotated values.

### VaultDynamicSecret

- Reads a dynamic endpoint such as `database/creds/app` (mount `database`, path
  `creds/app`; `requestHTTPMethod` defaults to `GET`, or `PUT` when `params` are given).
- `renewalPercent` defaults to `67` and may not exceed `90`: the operator renews the lease
  at that fraction of its TTL and re-issues credentials when renewal is no longer possible
  (for example at the role's max TTL).
- `revoke: true` revokes the Vault lease when the object is deleted; `false` lets the lease
  expire at the end of its TTL.
- `allowStaticCreds: true` is needed for static roles (for example database static roles
  whose password Vault rotates on a schedule rather than per request).

### VaultPKISecret

- Issues from `mount`/`role` with `commonName`, optional `altNames`, `ipSans`, `uriSans`,
  `otherSans`, `userIDs` and `ttl` (keep `ttl` within the role's `max_ttl`).
- `format` is `pem` (default), `der` or `pem_bundle`; `privateKeyFormat` defaults to `der`
  (`pkcs8` is the other choice); `excludeCNFromSans` defaults to `false`.
- Re-issues before expiry: `expiryOffset` (duration) sets how early, or `notAfter`
  (UTC `YYYY-MM-ddTHH:MM:SSZ`) pins an absolute expiry.
- With `destination.type: kubernetes.io/tls`, the operator writes `tls.key` = private key
  and `tls.crt` = certificate plus CA chain (the issuing CA is used when the chain is
  empty). `revoke: true` revokes the certificate in Vault when the object is deleted.
- `issuerRef` selects a specific issuer when the mount has more than one.

### Installation and upgrades

```bash
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp
helm search repo hashicorp/vault-secrets-operator --versions
helm install vault-secrets-operator hashicorp/vault-secrets-operator \
  --namespace vault-secrets-operator \
  --create-namespace \
  --version <VSO_CHART_VERSION>
```

- The docs install command uses namespace `vault-secrets-operator` for Helm (the Kustomize
  flow uses `vault-secrets-operator-system`); `--create-namespace` creates it.
- Pin `--version` to a chart release whose notes you have read. VSO `0.8.0` and later Helm
  charts ship the CRDs in `crds/` so `helm upgrade` updates them; upgrade with
  `helm upgrade --version <TARGET_VSO_VERSION> --namespace vault-secrets-operator vault-secrets-operator hashicorp/vault-secrets-operator`.
- Installing the operator does not install Vault. Point `VaultConnection.spec.address` at a
  Vault server reachable from the operator pod: the chart's in-cluster server, an external
  Vault URL with TLS, or a separate Helm release. The optional `csi.enabled=true` chart
  value installs the CSI provider alongside the operator (see
  [`../csi-provider/README.md`](../csi-provider/README.md)).

## Prerequisites

- Kubernetes 1.23+ (kind or minikube locally), `kubectl`, Helm 3.7+, `vault` CLI 1.15+.
- A Vault server reachable from the operator pod (`vault` CLI access for the setup steps).
- Kubernetes auth enabled and configured on that Vault, with the TokenReview API reachable
  from the Vault server (automatic when Vault runs inside the cluster).
- A ServiceAccount in the target namespace for `VaultAuth.spec.kubernetes.serviceAccount`,
  and a Kubernetes auth role bound to that name and namespace with explicit TTLs.
- For `VaultDynamicSecret`: the database secrets engine, a connection and a role
  ([`../../secrets/database/README.md`](../../secrets/database/README.md)).
- For `VaultPKISecret`: a PKI mount with an issuance role
  ([`../../secrets/pki/README.md`](../../secrets/pki/README.md)).
- For the walkthrough: `bash`, `sed`, `kubectl`, Helm, `vault` CLI and a free local port
  `8200`.

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). In short:

1. `kind create cluster --name vault-lab`, create namespace `vault-lab` (`K8S_NS`).
2. `helm install vault hashicorp/vault --namespace vault --create-namespace --set "server.dev.enabled=true" --set "injector.enabled=false"`
   (in-memory dev server, local development only) and
   `helm install vault-secrets-operator hashicorp/vault-secrets-operator --namespace vault-secrets-operator --create-namespace`.
3. `kubectl --namespace vault port-forward service/vault 8200:8200`, export `VAULT_ADDR`
   and `VAULT_TOKEN`, then `vault auth enable kubernetes` and
   `vault write auth/kubernetes/config kubernetes_host="https://kubernetes.default.svc:443"`.
4. `kubectl --namespace "$K8S_NS" create serviceaccount app`,
   `vault policy write app-secrets ../../policies/app-secrets.hcl`,
   `vault write auth/kubernetes/role/app ... token_ttl="20m" token_max_ttl="1h" token_num_uses=0`,
   `vault kv put secret/app/config ...`, and a lab PKI mount `pki_int` with role `web-role`.
5. Apply `vaultconnection.yaml`, `vaultauth.yaml`, `vaultstaticsecret.yaml` and
   `vaultpkisecret.yaml` from [`config/`](config/) (namespace substituted, address set to
   `http://vault.vault.svc:8200` for the lab) and wait for `Ready` conditions.
6. `kubectl get vaultconnections,vaultauths,vaultstaticsecrets,vaultdynamicsecrets,vaultpkisecrets`
   and inspect the destination Secrets' type and key names only.
7. `bash ../../verify.sh`, then [`rotate-revoke.md`](rotate-revoke.md).

## Verification

[`verify.sh`](verify.sh) is read-only and prints no secret values:

- Vault: status fields; the `app-secrets` policy paths and capabilities; the
  `auth/kubernetes/role/app` bindings and TTLs; KV metadata for `secret/app/config`; the
  `pki_int` mount and `web-role` settings (`allowed_domains`, `allow_subdomains`, `ttl`,
  `max_ttl`, `key_type`); optionally the `database/roles/app` TTLs.
- Kubernetes: the operator namespace and pods, each VSO custom resource's `Ready`,
  `SecretSynced` and `Healthy` conditions, and the type plus **key names** of
  `app-secret`, `web-tls` and `app-db-creds` (never their values).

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
| KV v2 config (`VaultStaticSecret`) | `vault kv put secret/app/config ...`; VSO rewrites `app-secret` within `refreshAfter` (60s) or on an update event and restarts `rolloutRestartTargets`. | `vault kv destroy -versions=<VERSION> secret/app/config`; delete the object to stop syncing. |
| Certificate (`VaultPKISecret`) | Delete and re-apply the object to force a re-issue; VSO also re-issues before expiry (`ttl` minus `expiryOffset`). | `vault write pki_int/revoke serial_number="<SERIAL_NUMBER>"`, or `spec.revoke: true` before deleting the object. |
| Database credentials (`VaultDynamicSecret`) | Delete and re-apply the object; VSO renews at `renewalPercent` (80 here) and re-issues when renewal fails. | Deleting the object with `spec.revoke: true` revokes the lease; or `vault lease revoke -prefix database/creds/app`. |
| Kubernetes auth role, policy | Re-run `vault write auth/kubernetes/role/app ...` / `vault policy write app-secrets ...`, then delete and re-apply the `VaultAuth`. | `vault delete auth/kubernetes/role/app`, then `vault token revoke -accessor "<ACCESSOR>"` or `vault token revoke -prefix auth/kubernetes/login`. |
| `VaultConnection` | Edit address or CA reference and re-apply. | Delete the object once no `VaultAuth` references it. |
| Dev root token | Uninstall the Helm release (in-memory server is discarded). | Real clusters: [`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md). |

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `VaultStaticSecret` stays not ready with a login error | `VaultAuth` role/service account mismatch, missing ServiceAccount, or wrong `mount` | Check the role's `bound_service_account_names`/`namespaces`, that service account `app` exists, and that `mount: kubernetes` matches the auth mount name. |
| `no such host` or `connection refused` from the operator | `VaultConnection.spec.address` not reachable from the operator pod | Use the in-cluster service DNS or an externally reachable URL; test from a pod in the operator namespace. |
| `x509: certificate signed by unknown authority` | Vault CA not trusted by the operator | Put the CA bundle in a Kubernetes Secret and set `caCertSecretRef`; keep `skipTLSVerify: false`. |
| Custom resource not found (`no matches for kind`) | CRDs not installed with the operator | List CRDs with `kubectl get crd` and look for `secrets.hashicorp.com`; upgrade the Helm release (VSO 0.8.0+ charts update CRDs). |
| Only `vaultconnections` shows `Ready=False` | First sync has not finished, or the address is wrong | `kubectl --namespace "$K8S_NS" describe vaultconnection vault` and read the condition message; verify the address. |
| Destination Secret missing or stale | `create: false` with no pre-existing Secret, or waiting for `refreshAfter` | Use `create: true`, or create the Secret first; trigger a sync by touching the object. |
| Manual edit to the destination Secret reverts | `hmacSecretData: true` (default) detected the drift | Expected. Change the Vault value instead, or set `hmacSecretData: false` if another controller owns the Secret. |
| Pods do not restart after rotation | `rolloutRestartTargets` names a missing object or the wrong `kind` | Use `Deployment`, `DaemonSet`, `StatefulSet` or `argo.Rollout` in the same namespace, with the exact `name`. |
| `VaultDynamicSecret` not ready | Database engine, connection or role `app` missing; or a static role without `allowStaticCreds` | Check the condition message, verify `vault read database/roles/app`, set `allowStaticCreds: true` for static roles. |
| `VaultPKISecret` not ready | Wrong mount/role, `commonName` outside the role's `allowed_domains`, or `ttl` above the role's `max_ttl` | Align `commonName`, `ttl` and the role; see the condition message. |

## Security notes

- **Least-privilege policy.** `app-secrets` has no wildcard, only `read` on KV v2 data and
  metadata, `read` on one dynamic database role and `create`/`update` on one PKI issue
  endpoint. Give each workload its own policy and role; do not share `app`.
- **Keep TLS verification on.** `skipTLSVerify: false` with `caCertSecretRef` for private
  CAs. `VaultConnection.headers` can carry routing hints, never credentials.
- **Explicit TTLs on every credential.** Kubernetes auth role `token_ttl="20m"`,
  `token_max_ttl="1h"`, `token_num_uses=0`; KV and PKI mounts tuned with default and max
  lease TTLs; certificate `ttl: "24h"`; dynamic leases renewed at a bounded
  `renewalPercent`.
- **Destination Secrets are ordinary Kubernetes Secrets.** Anyone with `get secrets` in the
  namespace can read them; restrict RBAC on Secrets and enable encryption at rest on the
  cluster. `hmacSecretData: true` detects out-of-band edits but does not hide the value.
- **Prefer dynamic and issued secrets.** `VaultDynamicSecret` and `VaultPKISecret` produce
  short-lived, Vault-managed credentials; static KV values should still be rotated on a
  schedule ([`../../secrets/database/README.md`](../../secrets/database/README.md),
  [`../../secrets/pki/README.md`](../../secrets/pki/README.md)).
- **Name-scope auth.** `VaultAuth.allowedNamespaces` and `vaultAuthGlobalRef` let you limit
  which namespaces may share an auth configuration; the target namespace's RBAC then
  decides who may create `VaultStaticSecret` objects.
- **Pin the operator chart version.** The CRDs and controller move together; review release
  notes before `helm upgrade`.
- **Revoke, do not just delete.** `revoke: true` on dynamic and PKI objects makes deletion
  end the lease or certificate in Vault as well.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Checks: [`verify.sh`](verify.sh)
- Rotation and revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling integrations: [`../agent-injector/README.md`](../agent-injector/README.md),
  [`../csi-provider/README.md`](../csi-provider/README.md),
  [`../vault-agent/README.md`](../vault-agent/README.md),
  [`../terraform/README.md`](../terraform/README.md)
- Auth and secrets: [`../../auth/kubernetes/README.md`](../../auth/kubernetes/README.md),
  [`../../secrets/kv/README.md`](../../secrets/kv/README.md),
  [`../../secrets/database/README.md`](../../secrets/database/README.md),
  [`../../secrets/pki/README.md`](../../secrets/pki/README.md)
- Operations: [`../../operations/raft-ha/README.md`](../../operations/raft-ha/README.md)
- Use cases: [`../../use-cases/mid/M1.3-vso-sync-kv-pki-dynamic.md`](../../use-cases/mid/M1.3-vso-sync-kv-pki-dynamic.md),
  [`../../use-cases/heavy/H1.6-zero-trust-k8s-multi-cluster.md`](../../use-cases/heavy/H1.6-zero-trust-k8s-multi-cluster.md)
