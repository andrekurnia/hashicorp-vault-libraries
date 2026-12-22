# Rotating and revoking — Secrets Store CSI provider

Commands assume `VAULT_ADDR` points at your Vault server, `VAULT_TOKEN` is an operator
token allowed to manage the `app` Kubernetes auth role, the `app-secrets` policy, the KV
secret and the optional `database`/`pki_int` roles, and `K8S_NS` is the namespace
holding the Secrets Store CSI objects from [`examples/basic/README.md`](examples/basic/README.md).
Never print a token or a mounted/synced secret value; inspect metadata, status and key
names only.

How the credential lifecycle works, so you know what a rotation has to touch:

- The Secrets Store CSI Driver calls the Vault provider during `ContainerCreation`. The
  provider logs in with the **pod's** service account through the `app` Kubernetes auth
  role, fetches the objects, and writes them into the CSI volume. The pod stays in
  `ContainerCreating` until the mount succeeds.
- With `csi.agent.enabled=true` (the Helm default), a Vault Agent sidecar in the provider
  pod caches and renews dynamic leases and tokens for the pods on that node. If that
  Agent container restarts, tokens created before the restart cannot be renewed and their
  leases are revoked when they expire.
- Mounted files are not rewritten just because a value changed in Vault. Deleting and
  recreating the pod (or `kubectl rollout restart`) forces a fresh login and a fresh
  mount. The driver's alpha secret rotation feature (`enableSecretRotation=true`,
  polled every `rotationPollInterval`) makes the driver re-request the objects on a
  timer; how quickly a rotated value lands in the mounted file depends on the driver and
  provider versions, so the steps below always finish with a pod restart where a
  guarantee is needed.

## 1. Force a fresh mount without touching Vault

```bash
# Restart the workload: new pod, new login, new mount, optionally new dynamic leases.
kubectl --namespace "$K8S_NS" rollout restart deployment/app
kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s

# Or delete the pod directly and let the Deployment recreate it.
kubectl --namespace "$K8S_NS" delete pod -l app=app
```

## 2. Rotate the KV v2 config secret

```bash
vault kv put secret/app/config \
  username="app" \
  password="<NEW_DB_PASSWORD>" \
  endpoint="https://api.internal.example"

# Version history and metadata only (never values).
vault kv metadata get secret/app/config

# Permanently destroy an old version that must not be recoverable.
vault kv destroy -versions=<VERSION> secret/app/config

# Pick up the new version in the mounted files and the synced Kubernetes Secret.
kubectl --namespace "$K8S_NS" rollout restart deployment/app
kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s
```

The synced Secret `app-config-sync` is updated when the new pod mounts the class; check
that it still has the same key names and a newer `metadata.resourceVersion` instead of
reading its values.

## 3. Rotate dynamic database credentials (only if the `db-creds` object is enabled)

```bash
# Revoke every lease issued through the database role, then remount for fresh users.
vault lease revoke -prefix database/creds/app

kubectl --namespace "$K8S_NS" rollout restart deployment/app
kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s
```

Each remount asks the provider for `database/creds/app` again. The Vault Agent sidecar may
serve a still-valid cached lease to pods on the same node; after a revoke or once the
lease is gone, Vault issues a new leased database user. The lease TTL comes from the
database role (`default_ttl`, `max_ttl`); set it explicitly when you create the role.

## 4. Rotate issued PKI certificates (only if the `web-cert` object is enabled)

```bash
# Serial numbers are public identifiers, not secrets.
vault list pki_int/certs

# Revoke one certificate, for example a leaked one.
vault write pki_int/revoke serial_number="<SERIAL_NUMBER>"

# Remount to issue a new certificate from pki_int/issue/web-role.
kubectl --namespace "$K8S_NS" rollout restart deployment/app
kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s
```

Keep the requested `ttl` shorter than the role's `max_ttl`, and plan the remount cadence
to be shorter than the certificate lifetime.

## 5. Rotate the Kubernetes auth binding and the policy

```bash
# Rewriting the role replaces its bindings and TTLs in place.
vault write auth/kubernetes/role/app \
  bound_service_account_names="app" \
  bound_service_account_namespaces="$K8S_NS" \
  token_policies="app-secrets" \
  token_ttl="20m" \
  token_max_ttl="1h" \
  token_num_uses=0

# Rewrite the policy from the checked-in file after editing it.
vault policy write app-secrets ../../policies/app-secrets.hcl

# New pods log in with the new binding and policy.
kubectl --namespace "$K8S_NS" rollout restart deployment/app
kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s
```

To cut every workload session off immediately, delete the role first (no new login can
succeed until it exists again), then revoke the tokens already issued:

```bash
vault delete auth/kubernetes/role/app

# List workload tokens minted by the Kubernetes auth login path.
vault list -format=json auth/token/accessors | jq -r '.[]' | while read -r acc; do
  vault token lookup -accessor "$acc" -format=json \
    | jq -r 'select(.data.path | startswith("auth/kubernetes/login")) | "\(.data.accessor) \(.data.display_name) ttl=\(.data.ttl)"'
done

vault token revoke -accessor "<ACCESSOR>"
vault token revoke -prefix auth/kubernetes/login
```

## 6. Rotate the Vault address, CA bundle or provider settings

```bash
# External Vault install (config/csi-values.yaml): edit externalVaultAddr or the pinned
# image tags, then upgrade the release. The provider pods restart automatically.
helm upgrade vault-csi hashicorp/vault --namespace <K8S_NS> -f ../../config/csi-values.yaml

# Lab install (Vault server and CSI provider in one release named "vault"):
helm upgrade vault hashicorp/vault --namespace "$K8S_NS" \
  --set "server.dev.enabled=true" --set "injector.enabled=false" --set "csi.enabled=true"

# Restart the provider DaemonSet explicitly if you changed only what it mounts (TLS files).
kubectl --namespace "$K8S_NS" rollout restart daemonset/vault-csi-provider
kubectl --namespace "$K8S_NS" rollout status daemonset/vault-csi-provider
```

If Vault's TLS certificate changed, install the new CA bundle in the provider pods before
the old certificate expires and keep `vaultSkipTLSVerify` at its default (false).

## 7. Remove the Kubernetes objects

```bash
kubectl --namespace "$K8S_NS" delete deployment app --ignore-not-found
kubectl --namespace "$K8S_NS" delete secretproviderclass vault-app --ignore-not-found
kubectl --namespace "$K8S_NS" delete secret app-config-sync --ignore-not-found
kubectl --namespace "$K8S_NS" delete serviceaccount app --ignore-not-found

# Provider + in-memory dev server (one release in the lab) and the CSI driver chart.
helm uninstall vault --namespace "$K8S_NS"
helm uninstall csi-secrets-store --namespace kube-system
kubectl delete namespace "$K8S_NS" --ignore-not-found

# kind / minikube: delete the local cluster when you are done.
kind delete cluster --name vault-lab
# minikube delete --profile vault-lab
```

The CSI driver chart installs cluster-scoped objects (CSIDriver, RBAC, CRDs). Uninstalling
it removes the driver for every workload in the cluster, so skip that line on a shared
cluster and remove only your namespace.

## 8. Remove the Vault-side objects (real cluster)

Skip this for the walkthrough: its Vault lived in memory inside the Helm release and is
gone after section 7. On a real Vault server:

```bash
vault delete auth/kubernetes/role/app
vault auth disable kubernetes/
vault policy delete app-secrets
vault kv metadata delete secret/app/config
vault secrets disable secret/
vault lease revoke -prefix database/creds/app

# Lab-only CA: disabling pki_int/ destroys the mount. Never disable a production CA mount
# casually; decommission intermediates through your PKI runbook instead.
# vault secrets disable pki_int/

# Confirm the removals.
vault auth list
vault policy list
vault secrets list
```

## 9. Rotate a compromised operator or root token

The walkthrough's root token belongs to the disposable dev server: uninstalling the Helm
release destroys it. For a real cluster follow
[`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md).

```bash
vault token revoke -accessor "<OLD_ACCESSOR>"
```

## 10. Clear the local shell

```bash
unset VAULT_TOKEN VAULT_ADDR K8S_NS POD
```
