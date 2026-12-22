# kubernetes — rotate, revoke and tear down

Every command below is destructive by design. Run Vault commands with an operator token (root on a
throwaway dev server, or a policy granting the Kubernetes auth management paths) and Kubernetes
commands with `kubectl` pointed at the lab cluster. Nothing here prints reviewer JWTs, issued tokens
or secret values.

## 1. Rotate the reviewer credential (Kubernetes side -> Vault config)

The reviewer is the ServiceAccount bound to `system:auth-delegator`, used by Vault to call the
TokenReview API.

```bash
# Issue a fresh 1-hour reviewer token and re-register it with Vault (reads from file, never echoed).
umask 077
kubectl create token vault-reviewer -n default --duration=1h > /tmp/reviewer-token
chmod 600 /tmp/reviewer-token

export K8S_HOST="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')"
export K8S_CA_CERT=/tmp/k8s-ca.crt K8S_REVIEWER_JWT_FILE=/tmp/reviewer-token
bash config/configure-kubernetes-auth.sh
```

If you use the in-cluster model (Vault runs in a pod with its own ServiceAccount bound to
`system:auth-delegator`, Vault 1.9.3+), rotation is automatic: the plugin re-reads the pod's
projected service account token. In that model, do not set `token_reviewer_jwt` or
`disable_local_ca_jwt=true`.

```bash
# Optional: move to "caller JWT as reviewer" (no stored reviewer JWT at all).
# The caller's own service account token must carry system:auth-delegator, and Vault must run
# in Kubernetes with disable_local_ca_jwt=true so it does not fall back to local credentials.
vault write auth/kubernetes/config \
  kubernetes_host="$K8S_HOST" \
  kubernetes_ca_cert=@/tmp/k8s-ca.crt \
  disable_local_ca_jwt=true
```

## 2. Rotate the projected token audience and the role

Changing the audience is a two-sided change: project new tokens in Kubernetes and update the role.

```bash
# 1. Edit config/kubernetes/app-serviceaccount-deployment.yaml: set the new audience on BOTH
#    the projected serviceAccountToken and the role payload, then re-apply the Deployment
#    (replace the <APP_IMAGE> placeholder with your image, as in the walkthrough).
sed "s|<APP_IMAGE>|hashicorp/vault:1.15|" config/kubernetes/app-serviceaccount-deployment.yaml \
  | kubectl apply -f -
kubectl rollout restart deployment/app -n default

# 2. Update the role (use the same audience value as the projected token).
vault write auth/kubernetes/role/app - < config/kubernetes-role-app.json
vault read auth/kubernetes/role/app | grep -E 'audience|bound_service_account|token_(ttl|max_ttl|policies)'
```

Tokens issued before the change stay valid until `token_ttl` / `token_max_ttl` expires; pods pick
up the new projected token automatically (kubelet rotates it before `expirationSeconds`).

## 3. Rotate tokens and revoke leases

```bash
# Revoke every token issued through this mount's login path (root / sudo on the path).
# -mode=path replaces the old -prefix flag on Vault 1.15+.
vault token revoke -mode=path "auth/kubernetes/login"
# Older CLIs: vault token revoke -prefix "auth/kubernetes/login/"

# Or revoke individual tokens by accessor (listing accessors requires sudo).
vault list -format=json auth/token/accessors | grep -o '"[^"]*"' | tr -d '"'
vault token revoke -accessor "<ACCESSOR>"

# Revoke leases created by those tokens (dynamic secrets, certificates, ...).
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix "<MOUNT>/creds/<ROLE>"
```

## 4. Remove the example artefacts

```bash
# Vault side: delete role, policies, KV data, then disable the auth method.
# Disabling auth/kubernetes/ revokes all tokens it issued and removes its config and roles.
vault delete auth/kubernetes/role/app
vault policy delete app-read-config
vault policy delete kubernetes-login
vault kv metadata delete secret/app/config
vault secrets disable secret/
vault auth disable kubernetes/
```

```bash
# Kubernetes side: remove the app workload, the ServiceAccount and the reviewer binding.
kubectl delete -f config/kubernetes/app-serviceaccount-deployment.yaml --ignore-not-found
kubectl delete clusterrolebinding vault-reviewer-auth-delegator --ignore-not-found
kubectl delete serviceaccount vault-reviewer -n default --ignore-not-found
rm -f /tmp/reviewer-token /tmp/k8s-ca.crt
```

## 5. Verify removal

```bash
vault auth list
vault policy list
vault secrets list
kubectl get sa,deploy -n default
```

Expected: `kubernetes/` is gone from `vault auth list`; the two policies and `secret/` are gone;
`vault-reviewer` and `app` objects no longer exist in Kubernetes. Then:

```bash
bash verify.sh || true   # reports the missing mount as [FAIL]; expected after teardown
```

## 6. Stop the in-memory dev server

Press `Ctrl+C` in the terminal running `vault server -dev`; all state is discarded with the process.

```bash
unset VAULT_TOKEN VAULT_ADDR K8S_HOST K8S_CA_CERT K8S_REVIEWER_JWT_FILE
rm -f /tmp/reviewer-token /tmp/k8s-ca.crt /tmp/k8s-token
```
