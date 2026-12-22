# Rotating and revoking — Vault Agent Injector

Commands assume `VAULT_ADDR` points at your Vault server, `VAULT_TOKEN` is an operator
token allowed to manage the `app` Kubernetes auth role, the `app-secrets` policy and the
KV secret, and `K8S_NS` is the namespace that holds the `app` Deployment from
[`examples/basic/README.md`](examples/basic/README.md). Never print a token; revoke by
accessor or by prefix.

## 1. Restart pods to rotate their Vault tokens

Each injected agent authenticates with the pod's service account and renews its token
until `token_max_ttl` (`1h` here). A rolling restart replaces the pods, and with them the
agent tokens and the rendered files:

```bash
kubectl --namespace "$K8S_NS" rollout restart deployment/app
kubectl --namespace "$K8S_NS" rollout status deployment/app --timeout=180s
```

Optional: revoke the tokens the old pods still hold (they expire on their own at
`token_max_ttl` at the latest):

```bash
# Show tokens minted by the Kubernetes auth login path (accessors and TTLs only).
vault list -format=json auth/token/accessors | jq -r '.[]' | while read -r acc; do
  vault token lookup -accessor "$acc" -format=json \
    | jq -r 'select(.data.path | startswith("auth/kubernetes/login")) | "\(.data.accessor) \(.data.display_name) ttl=\(.data.ttl)"'
done

# Revoke one token by accessor, or every token under the login prefix.
vault token revoke -accessor "<ACCESSOR>"
vault token revoke -prefix auth/kubernetes/login
```

Delete the pods first if you want the tokens to stay revoked: a running agent logs in
again as soon as it cannot renew.

## 2. Rotate the Kubernetes auth role binding

```bash
# Rewriting the role replaces its bindings and TTLs in place; pods pick the new values
# up on their next login (rolling restart to force it now).
vault write auth/kubernetes/role/app \
  bound_service_account_names="app" \
  bound_service_account_namespaces="$K8S_NS" \
  token_policies="app-secrets" \
  token_ttl="20m" \
  token_max_ttl="1h" \
  token_num_uses=0
```

If the service account name or namespace changes, update
[`config/deployment.yaml`](config/deployment.yaml) (`serviceAccountName`),
[`config/serviceaccount.yaml`](config/serviceaccount.yaml) and the role together, then
`kubectl apply` and roll the Deployment.

To cut every pod off from Vault immediately:

```bash
vault delete auth/kubernetes/role/app
```

## 3. Rotate the policy

```bash
# Rewrite the policy from the checked-in file; tokens pick it up on the next request.
vault policy write app-secrets ../../policies/app-secrets.hcl
```

To tighten access, edit `policies/app-secrets.hcl`, re-run the command and roll the pods.

## 4. Rotate the KV v2 config secret

```bash
vault kv put secret/app/config \
  username="app" \
  password="<NEW_DB_PASSWORD>" \
  endpoint="https://api.internal.example"

# Version history and metadata only (never values).
vault kv metadata get secret/app/config

# Permanently destroy a version that must not be recoverable.
vault kv destroy -versions=<VERSION> secret/app/config
```

The injected agent re-renders non-leased KV v2 secrets on its static render interval.
To pick the new version up immediately, roll the Deployment (section 1).

## 5. Revoke dynamic database leases

```bash
# If the database secrets engine is configured for this deployment:
vault lease revoke -prefix database/creds/app
vault lease revoke "<LEASE_ID>"
```

Rolling the pods after the revoke makes the agent request fresh credentials.

## 6. Rotate the dev root token / operator token

The Helm dev-mode server's root token is disposable: uninstalling the release destroys it.
On a real cluster, follow
[`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md) and
revoke the old operator token by accessor once the replacement works:

```bash
vault token revoke -accessor "<OLD_ACCESSOR>"
```

## 7. Remove the Kubernetes objects

```bash
kubectl --namespace "$K8S_NS" delete deployment app
kubectl --namespace "$K8S_NS" delete serviceaccount app

# Removes the in-cluster dev server and the injector (Helm release named "vault").
helm uninstall vault --namespace "$K8S_NS"
kubectl delete namespace "$K8S_NS"

# kind / minikube: delete the local cluster when you are done.
kind delete cluster --name vault-lab
# minikube delete --profile vault-lab
```

## 8. Remove the Vault-side objects (real cluster)

Skip this section for the walkthrough: its Vault lived in memory inside the Helm release
and is gone after section 7. On a real Vault server:

```bash
vault delete auth/kubernetes/role/app
vault auth disable kubernetes/
vault policy delete app-secrets
vault kv metadata delete secret/app/config
vault secrets disable secret/

# Confirm the removals.
vault auth list
vault policy list
vault secrets list
```

## 9. Clear the local shell

```bash
unset VAULT_TOKEN VAULT_ADDR K8S_NS POD
```
