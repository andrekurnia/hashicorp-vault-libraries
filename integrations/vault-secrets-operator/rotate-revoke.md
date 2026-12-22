# Rotating and revoking — Vault Secrets Operator

Commands assume `VAULT_ADDR` points at your Vault server, `VAULT_TOKEN` is an operator
token allowed to manage the `app` Kubernetes auth role, the `app-secrets` policy, the KV
secret and the `pki_int` role, and `K8S_NS` is the namespace holding the VSO custom
resources from [`examples/basic/README.md`](examples/basic/README.md). Never print a
token or a destination Secret value; inspect metadata and conditions only.

## 1. Stop sync without deleting history

```bash
# Pause one sync by deleting its custom resource; the destination Secret stays until you
# delete it explicitly. Re-apply the manifest from config/ to resume.
kubectl --namespace "$K8S_NS" delete vaultstaticsecret app-config --ignore-not-found
```

Deleting a `VaultDynamicSecret` with `spec.revoke: true` revokes its Vault lease; deleting
a `VaultPKISecret` with `spec.revoke: true` revokes the issued certificate. Deleting a
`VaultStaticSecret` leaves the KV data in Vault untouched.

## 2. Rotate the synced KV v2 config secret

```bash
vault kv put secret/app/config \
  username="app" \
  password="<NEW_DB_PASSWORD>" \
  endpoint="https://api.internal.example"

# Version history and metadata only (never values).
vault kv metadata get secret/app/config

# Permanently destroy an old version that must not be recoverable.
vault kv destroy -versions=<VERSION> secret/app/config
```

VSO re-reads Vault on the next `refreshAfter` (60s in
[`config/vaultstaticsecret.yaml`](config/vaultstaticsecret.yaml)) or sooner on an update
event, rewrites the `app-secret` Secret and, because `hmacSecretData: true`, reverts manual
edits to that Secret on the next sync. Workloads named in `rolloutRestartTargets` restart
when the data changes.

## 3. Rotate issued PKI certificates

```bash
# Force a re-issue: delete the object and apply its manifest again.
kubectl --namespace "$K8S_NS" delete vaultpkisecret web-tls --ignore-not-found
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/vaultpkisecret.yaml | kubectl apply -f -

# Revoke a specific certificate in Vault (serial numbers are public identifiers).
vault list pki_int/certs
vault write pki_int/revoke serial_number="<SERIAL_NUMBER>"
```

VSO also re-issues on its own before expiry (`ttl` minus `expiryOffset`). Set
`spec.revoke: true` on the `VaultPKISecret` if deleting the object should revoke the
certificate as well.

## 4. Rotate dynamic database credentials

```bash
# Delete the VaultDynamicSecret to drop the destination Secret (revoke: true also revokes
# the lease), then apply the manifest again for a fresh lease.
kubectl --namespace "$K8S_NS" delete vaultdynamicsecret app-db-creds --ignore-not-found
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/vaultdynamicsecret.yaml | kubectl apply -f -

# Or revoke the leases directly; VSO notices the failed renewal and re-issues.
vault lease revoke -prefix database/creds/app
```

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

# Force the operator to log in again with the new settings.
kubectl --namespace "$K8S_NS" delete vaultauth app-kubernetes --ignore-not-found
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/vaultauth.yaml | kubectl apply -f -
```

To cut every operator session off immediately, delete the role first (the operator cannot
log in again until the role exists), then revoke the tokens it already holds:

```bash
vault delete auth/kubernetes/role/app

# List operator/workload tokens minted by the Kubernetes auth login path.
vault list -format=json auth/token/accessors | jq -r '.[]' | while read -r acc; do
  vault token lookup -accessor "$acc" -format=json \
    | jq -r 'select(.data.path | startswith("auth/kubernetes/login")) | "\(.data.accessor) \(.data.display_name) ttl=\(.data.ttl)"'
done

vault token revoke -accessor "<ACCESSOR>"
vault token revoke -prefix auth/kubernetes/login
```

## 6. Rotate the Vault connection

```bash
# Edit config/vaultconnection.yaml (address or CA reference), then re-apply it.
sed "s#<K8S_NS>#$K8S_NS#g" ../../config/vaultconnection.yaml | kubectl apply -f -
```

If Vault's TLS certificate changed, put the new CA bundle into the Kubernetes Secret
referenced by `caCertSecretRef` before the old certificate expires. Keep
`skipTLSVerify: false`.

## 7. Remove the Kubernetes objects

```bash
kubectl --namespace "$K8S_NS" delete vaultstaticsecret app-config --ignore-not-found
kubectl --namespace "$K8S_NS" delete vaultdynamicsecret app-db-creds --ignore-not-found
kubectl --namespace "$K8S_NS" delete vaultpkisecret web-tls --ignore-not-found
kubectl --namespace "$K8S_NS" delete vaultauth app-kubernetes --ignore-not-found
kubectl --namespace "$K8S_NS" delete vaultconnection vault --ignore-not-found
kubectl --namespace "$K8S_NS" delete secret app-secret web-tls app-db-creds --ignore-not-found
kubectl --namespace "$K8S_NS" delete serviceaccount app --ignore-not-found

# Operator and the in-memory dev server (their releases own the CRDs and the dev data).
helm uninstall vault-secrets-operator --namespace vault-secrets-operator
helm uninstall vault --namespace vault
kubectl delete namespace "$K8S_NS" vault vault-secrets-operator --ignore-not-found

# kind / minikube: delete the local cluster when you are done.
kind delete cluster --name vault-lab
# minikube delete --profile vault-lab
```

## 8. Remove the Vault-side objects (real cluster)

Skip this for the walkthrough: its Vault lived in memory inside the Helm release and is
gone after section 7. On a real Vault server:

```bash
vault delete auth/kubernetes/role/app
vault auth disable kubernetes/
vault policy delete app-secrets
vault kv metadata delete secret/app/config
vault secrets disable secret/

# Lab-only CA: disabling pki_int/ destroys the mount. Never disable a production CA mount
# casually; decommission intermediates through your PKI runbook instead.
vault secrets disable pki_int/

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
unset VAULT_TOKEN VAULT_ADDR K8S_NS
```
