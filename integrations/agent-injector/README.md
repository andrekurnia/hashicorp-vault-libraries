# Vault Agent Injector — annotation-driven secret injection for Kubernetes pods

Edition: Vault OSS (all examples are OSS-only)
Minimum versions: Vault 1.15+ and the Vault Helm chart (Helm 3.6+ to install it); the chart's injector image is `hashicorp/vault-k8s` and the injected sidecar runs the official `hashicorp/vault` image (Vault 1.3.1+ is required by the admission controller).

The Vault Agent Injector is a Kubernetes mutating admission webhook. When a pod carries
`vault.hashicorp.com/agent-inject: "true"`, the injector rewrites the pod before it is
scheduled: it adds an init container and a sidecar that both run Vault Agent, mounts a
shared secrets volume, and configures auto-auth against Vault. Vault renders the requested
secrets into files under `/vault/secrets`. The application image stays unchanged and never
contains Vault client code.

## What it is

A Deployment in the cluster (pods labelled `app.kubernetes.io/name=vault-agent-injector`,
`component=webhook`) plus a `MutatingWebhookConfiguration`. Every pod creation is shown to
the injector, which acts only on pods that opt in through annotations:

| Annotation on the app pod ([`config/deployment.yaml`](config/deployment.yaml)) | Effect |
| --- | --- |
| `vault.hashicorp.com/agent-inject: "true"` | Opts the pod in. Default `"false"`. |
| `vault.hashicorp.com/role: "app"` | Vault Kubernetes auth role the injected agent logs in with (required unless `agent-configmap` is used). |
| `vault.hashicorp.com/auth-path: "auth/kubernetes"` | Kubernetes auth mount path (this is also the default). |
| `vault.hashicorp.com/agent-inject-secret-db-creds: "database/creds/app"` | Renders Vault path `database/creds/app` into `/vault/secrets/db-creds` (`<NAME>` = file name). |
| `vault.hashicorp.com/agent-inject-template-db-creds: \|` | Go template for `<NAME>`; dynamic secrets use `.Data.username` and `.Data.password`. |
| `vault.hashicorp.com/agent-inject-secret-app-config: "secret/data/app/config"` | Renders the KV v2 secret into `/vault/secrets/app-config`. |
| `vault.hashicorp.com/agent-inject-template-app-config: \|` | Go template for `<NAME>`; KV v2 values use `.Data.data.<key>`. |
| `vault.hashicorp.com/agent-inject-perms-db-creds: "0600"` | Octal permissions of `/vault/secrets/db-creds`. |
| `vault.hashicorp.com/agent-inject-perms-app-config: "0600"` | Octal permissions of `/vault/secrets/app-config`. |
| `vault.hashicorp.com/agent-inject-containers: "app"` | Mounts the secrets volume only into the named container(s); default is all containers in the pod. |
| `vault.hashicorp.com/tls-secret: "<K8S_TLS_SECRET>"` | Kubernetes Secret in the pod's namespace holding the Vault CA certificate; the injector mounts it at `/vault/tls`. |

Files in this folder:

| File | Purpose |
| --- | --- |
| [`config/deployment.yaml`](config/deployment.yaml) | Annotated Deployment: KV v2 config plus dynamic database credentials, owner-only file permissions, TLS secret hook. |
| [`config/serviceaccount.yaml`](config/serviceaccount.yaml) | The `app` ServiceAccount the auth role binds. |
| [`config/injector-values.yaml`](config/injector-values.yaml) | Helm values that install the injector only, pointed at an external Vault via `global.externalVaultAddr`. |
| [`policies/app-secrets.hcl`](policies/app-secrets.hcl) | Read-only policy for the injected token: KV v2 data/metadata and `database/creds/app`. |
| [`examples/basic/README.md`](examples/basic/README.md) | Runnable walkthrough on a local kind/minikube cluster. |
| [`verify.sh`](verify.sh) | Read-only checks (Vault reads plus `kubectl get`); never prints secret values. |
| [`rotate-revoke.md`](rotate-revoke.md) | Rotation and revocation runbook. |

## When to use it / When NOT to use it

Use the injector when:

- pods should receive secrets as files at a conventional path (`/vault/secrets/<name>`)
  with no Vault client library in the application image,
- you want secrets available before the main container starts (the init container renders
  first) and kept current afterwards (the sidecar renews leases and re-renders),
- you run Kubernetes but do not want CRDs or a controller: configuration lives in pod
  annotations,
- the workload authenticates with its Kubernetes service account (Kubernetes auth).

Do not use the injector when:

- you need secrets in native Kubernetes `Secret` objects that other controllers read, or
  you want a declarative CRD with rollout triggers — that is the operator
  ([`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md)),
- secrets should be mounted as a CSI volume, possibly synced into Kubernetes Secrets
  ([`../csi-provider/README.md`](../csi-provider/README.md)),
- the workload runs outside Kubernetes — use Vault Agent directly
  ([`../vault-agent/README.md`](../vault-agent/README.md)) or Terraform
  ([`../terraform/README.md`](../terraform/README.md)) for deploy-time secrets,
- you cannot grant the injector's mutating webhook a cluster-wide role. The injector is a
  cluster-scoped admission controller; if that is unacceptable, use the operator or CSI
  provider, which act only on the objects they are asked to reconcile.

## How it works

### Admission-time mutation

The injector is a Deployment behind a `MutatingWebhookConfiguration`. At pod admission it
checks `vault.hashicorp.com/agent-inject`; when it is `"true"` it adds to the pod:

- init container `vault-agent-init` — authenticates, renders each requested secret once,
  then exits (so `app` only starts after `/vault/secrets` is populated). Controlled by
  `vault.hashicorp.com/agent-pre-populate` (default `true`).
- sidecar container `vault-agent` — keeps the token renewed and re-renders templates
  (renewable leases at about 2/3 of their lease, non-renewable leased dynamic secrets at
  `template-lease-renewal-threshold`, default 0.9, and static KV v2 secrets every
  `template-static-secret-render-interval`).
- a shared secrets volume mounted at `/vault/secrets` (override per pod with
  `vault.hashicorp.com/secret-volume-path` or per secret with
  `vault.hashicorp.com/secret-volume-path-<NAME>`), plus a config volume for the agent.
- a Kubernetes auth auto-auth method using a projected token for the pod's service
  account (`serviceAccountName`), with `auth-path` (default `auth/kubernetes`) and `role`.

The init-only mode `vault.hashicorp.com/agent-pre-populate-only: "true"` skips the sidecar
and is the recommended shape for `Job` and `CronJob` pods: secrets are rendered once and
the pod terminates cleanly.

### Agent lifecycle inside the pod

The injected containers run the same Vault Agent as
[`../vault-agent/README.md`](../vault-agent/README.md), configured by the injector:

- **Auth:** Kubernetes auth with the role named by `vault.hashicorp.com/role`. When Vault
  is not the chart's in-cluster server, point the injector at it with
  `global.externalVaultAddr` in Helm values (see [`config/injector-values.yaml`](config/injector-values.yaml));
  `injector.externalVaultAddr` still works but is deprecated. Per-pod overrides:
  `vault.hashicorp.com/service`, `vault.hashicorp.com/tls-secret`,
  `vault.hashicorp.com/ca-cert`, `vault.hashicorp.com/client-cert` /
  `vault.hashicorp.com/client-key`, `vault.hashicorp.com/tls-server-name`,
  `vault.hashicorp.com/tls-skip-verify`, `vault.hashicorp.com/auth-type`,
  `vault.hashicorp.com/auth-min-backoff` / `auth-max-backoff` (Vault 1.11+),
  `vault.hashicorp.com/agent-auto-auth-exit-on-err` and the `auth-config-<key>` escape
  hatch.
- **Renewal and revocation:** the sidecar renews the token until its `token_max_ttl`.
  `vault.hashicorp.com/agent-revoke-on-shutdown: "true"` makes it revoke its own token on
  shutdown (`agent-revoke-grace`, default `5s`); the injector-wide `revokeOnShutdown`
  default is `false`, so tokens normally expire by TTL.
- **Token sharing:** `vault.hashicorp.com/agent-inject-token: "true"` writes the agent
  token to `/vault/secrets/token` so other containers can call Vault through
  `vault.hashicorp.com/proxy-address`. Off by default — leaving it off keeps the token
  inside the agent.
- **Caching:** `vault.hashicorp.com/agent-cache-enable: "true"` turns on the agent cache
  (with `agent-cache-use-auto-auth-token: "force"`) so init container and sidecar share
  leases instead of re-reading Vault.
- **Resources and identity:** `agent-limits-cpu` (default `500m`), `agent-limits-mem`
  (`128Mi`), `agent-requests-cpu` (`250m`), `agent-requests-mem` (`64Mi`), ephemeral
  storage variants, `agent-run-as-user` (`100`), `agent-run-as-group` (`1000`),
  `agent-set-security-context` (`true`), `agent-run-as-same-user`, `agent-image`
  (default `hashicorp/vault:2.2.2`; `agent-binary` selects `vault` or `vault-client` with
  `vault-k8s` 1.8+), `log-level` (`info`), `log-format` (`standard` or `json`),
  `agent-extra-secret`, `agent-json-patch`, `agent-init-json-patch`.
- **Rendering controls:** `template-config-exit-on-retry-failure` (default `true` for the
  injector, unlike standalone agent), `template-static-secret-render-interval`,
  `template-lease-renewal-threshold`, `template-max-connections-per-host`,
  `error-on-missing-key-<NAME>` (default `false`), `agent-inject-file-<NAME>` (rename the
  output file), `agent-inject-template-file-<NAME>` (template from a ConfigMap key),
  `agent-inject-command-<NAME>` (command run after each render),
  `agent-inject-default-template` (`map` or `json`), `preserve-secret-case`,
  `agent-configmap` (bring your own agent config, in which case `role` is not needed).

The Go template helpers and secret shapes are identical to standalone agent templates:
`.Data.data.<key>` for KV v2 at `secret/data/...`, `.Data.<key>` for dynamic secrets such
as `database/creds/app`, and the `pkiCert` helper for `pki/issue/...`.

### Installation

With the Vault Helm chart, `injector.enabled` defaults to `global.enabled`. Either install
the server and injector together (as the walkthrough does with `server.dev.enabled=true`)
or install only the injector against an external Vault:

```bash
helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp
helm install vault-injector hashicorp/vault \
  --namespace <K8S_NS> \
  -f config/injector-values.yaml
```

Setting `global.externalVaultAddr` disables the Vault server deployment in that release.
The injector performs Kubernetes `TokenReview` calls, so the chart creates the service
account and cluster role it needs. When the injector is not reachable at admission time,
`injector.webhook.failurePolicy` decides: `Ignore` (chart default) admits the pod without
an agent and without secrets; `Fail` keeps the pod pending. Pick `Fail` if running without
secrets is worse than not running.

## Prerequisites

- A Kubernetes cluster on a currently supported release; locally kind or minikube.
- `kubectl`, Helm 3.6+ and `vault` CLI 1.15+.
- A Vault server reachable **from the pods**: either the chart's in-cluster server or an
  external Vault URL passed as `global.externalVaultAddr` (TLS recommended, with the CA in
  a Kubernetes Secret referenced by `vault.hashicorp.com/tls-secret`).
- Kubernetes auth enabled and configured (`vault auth enable kubernetes`,
  `vault write auth/kubernetes/config ...`).
- For the dynamic database template: the database secrets engine with a role named `app`
  ([`../../secrets/database/README.md`](../../secrets/database/README.md)). Without it,
  drop the `db-creds` annotations; a template pointing at a missing path keeps retrying.
- For the walkthrough: `bash`, `sed`, `kubectl`, Helm 3.6+, `vault` CLI and a free local
  port `8200`.

## Step-by-step walkthrough

The full runnable sequence is in [`examples/basic/README.md`](examples/basic/README.md). In short:

1. `kind create cluster --name vault-lab` (or `minikube start`) and create namespace
   `vault-lab`.
2. `helm install vault hashicorp/vault --namespace vault-lab --set "server.dev.enabled=true"`
   installs an in-memory dev server plus the injector; wait for `pod/vault-0`.
3. `kubectl port-forward service/vault 8200:8200`, then export `VAULT_ADDR` and `VAULT_TOKEN`.
4. `vault auth enable kubernetes` and
   `vault write auth/kubernetes/config kubernetes_host="https://kubernetes.default.svc:443"`.
5. `vault policy write app-secrets ../../policies/app-secrets.hcl` and
   `vault write auth/kubernetes/role/app` with `bound_service_account_names="app"`,
   `bound_service_account_namespaces="$K8S_NS"`, `token_policies="app-secrets"`,
   `token_ttl="20m"`, `token_max_ttl="1h"`, `token_num_uses=0`.
6. `vault kv put secret/app/config ...`, apply the ServiceAccount and a lab copy of the
   annotated Deployment (tailored by `sed`: namespace substituted, `tls-secret` and the
   `db-creds` annotations dropped because the lab Vault is plain HTTP with no database
   engine).
7. Inspect the injected init container, sidecar and `/vault/secrets` file names.
8. `bash ../../verify.sh` and then [`rotate-revoke.md`](rotate-revoke.md).

## Verification

[`verify.sh`](verify.sh) is read-only and prints no secret values. It uses Vault read
commands and `kubectl get` only — never `kubectl exec`, never `/vault/secrets`:

- Vault: status fields, the `app-secrets` policy paths and capabilities, the
  `auth/kubernetes/role/app` binding and TTL fields, the Kubernetes auth config fields
  (`kubernetes_host`, `issuer`, `disable_local_ca_jwt`), and `secret/app/config` metadata.
- Kubernetes: the injector pod, the `app` pod's `phase`, its `agent-inject`, `role`,
  `auth-path` and `agent-inject-secret-*` annotations, its init container names
  (`vault-agent-init`), its container names (`app`, `vault-agent`) and each container's
  ready flag.

```bash
export VAULT_ADDR="<VAULT_ADDR>"
export VAULT_TOKEN="<OPERATOR_TOKEN>"
export K8S_NS="<K8S_NS>"
bash verify.sh
```

## Rotation and revocation

[`rotate-revoke.md`](rotate-revoke.md) is the runbook. Summary:

| What | Rotate | Revoke |
| --- | --- | --- |
| Agent token in each pod | Rolling restart: `kubectl rollout restart deployment/app`. Auto-auth also re-authenticates at `token_max_ttl` (`1h`). | Stop/delete the pod first, then `vault token revoke -accessor "<ACCESSOR>"` or `vault token revoke -prefix auth/kubernetes/login`. |
| Kubernetes auth role | Re-run `vault write auth/kubernetes/role/app ...` with the new binding or TTLs. | `vault delete auth/kubernetes/role/app` cuts off every new login. |
| Policy | `vault policy write app-secrets ../../policies/app-secrets.hcl` after editing the file. | Overwrite it with a deny-only file or delete the role that uses it. |
| KV v2 config secret | `vault kv put secret/app/config ...` (new version); roll the Deployment to render immediately. | `vault kv destroy -versions=<VERSION> secret/app/config`. |
| Dynamic database leases | The sidecar re-reads at ~90% of the lease TTL. | `vault lease revoke -prefix database/creds/app`, then roll the pods. |
| Dev root token | Uninstall the Helm release (the in-memory server is discarded). | Real clusters: [`../../operations/rekey/rotate-revoke.md`](../../operations/rekey/rotate-revoke.md). |

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Pod stays in `Init:0/1` | `vault-agent-init` cannot authenticate or render | `kubectl logs <pod> -c vault-agent-init`: look for permission denied (policy/path), `service account name not authorized` (role binding), or TLS errors. |
| `service account name not authorized` / `namespace not permitted` | Role `bound_service_account_names` / `bound_service_account_namespaces` do not match the pod | Fix the role to match `serviceAccountName` and the namespace, or the pod to match the role. |
| `no such host` or `connection refused` from the agent | Injector's Vault address is not reachable from the pod | Use an in-cluster or externally reachable `global.externalVaultAddr`; check DNS and network policy. |
| `x509: certificate signed by unknown authority` | Vault TLS certificate not trusted inside the pod | Create the CA Secret and set `vault.hashicorp.com/tls-secret`; avoid `tls-skip-verify`. |
| `permission denied` reading a secret path | Policy missing, or KV v2 path given without `data/` | Grant the exact path in [`policies/app-secrets.hcl`](policies/app-secrets.hcl); KV v2 reads use `secret/data/...`. |
| Template retries, or the file is missing/empty | Wrong key name, or a secret annotation pointing at a path that does not exist | Check the sidecar logs; set `vault.hashicorp.com/error-on-missing-key-<NAME>: "true"` to fail fast; remove annotations for engines you do not run. |
| Rendered file shows `map[...]` or nothing useful | Custom template used `.Data.username` for KV v2, or no template at all | KV v2 lives under `.Data.data.<key>`; or drop the template and use `agent-inject-default-template: "json"`. |
| Pods are not injected at all | Missing `agent-inject: "true"`, or injector not running | Check the pod's annotations and `kubectl get pods` for `vault-agent-injector`; if the injector was down at admission, `failurePolicy: Ignore` let the pod start without secrets — restart the pod. |
| Init container ran but there is no sidecar | `vault.hashicorp.com/agent-pre-populate-only: "true"` | Remove the annotation if the files must stay fresh. |
| No `/vault/secrets` directory in my container | `vault.hashicorp.com/agent-inject-containers` does not list the container | Add the container name to the annotation or remove it. |

## Security notes

- **Least-privilege policy per workload.** `app-secrets` is read-only, has no wildcard and
  grants nothing on `/auth` or `/sys`. Give each workload its own Kubernetes auth role and
  policy rather than sharing `app`.
- **The role binds namespace and service account.** A token from any other service
  account, or the same name in another namespace, is rejected by Vault.
- **Explicit TTLs on every auth role.** `token_ttl="20m"`, `token_max_ttl="1h"` and
  `token_num_uses=0` (mandatory for auto-auth, which does not support limited-use tokens).
  Mount lease TTLs are set on the mount itself
  ([`../../secrets/kv/README.md`](../../secrets/kv/README.md)).
- **Keep the injected token inside the agent.** Leave `vault.hashicorp.com/agent-inject-token`
  at its default `false` unless a container genuinely needs to call Vault; if it does,
  restrict that container's `agent-inject-containers` membership.
- **Owner-only files.** Set `agent-inject-perms-<NAME>: "0600"` for every rendered secret;
  the injector's default permissions are looser.
- **Always verify Vault's TLS certificate.** Use `vault.hashicorp.com/tls-secret` with the
  CA certificate. `tls-skip-verify` should stay off outside a throwaway lab.
- **Prefer dynamic secrets.** `database/creds/app` yields leased credentials the sidecar
  re-reads and Vault expires; KV values need periodic rotation
  ([`../../secrets/database/README.md`](../../secrets/database/README.md),
  [`../../secrets/kv/README.md`](../../secrets/kv/README.md)).
- **Choose the webhook failure policy deliberately.** `Ignore` keeps pods scheduling when
  the injector is down — without secrets. Use `Fail` where a pod without secrets must not
  run.
- **Pin images.** Pin `injector.image.tag` and `injector.agentImage.tag` in Helm values so
  a chart upgrade does not silently change the admission controller or the agent.

## Related

- Walkthrough: [`examples/basic/README.md`](examples/basic/README.md)
- Checks: [`verify.sh`](verify.sh)
- Rotation and revocation: [`rotate-revoke.md`](rotate-revoke.md)
- Sibling integrations: [`../vault-agent/README.md`](../vault-agent/README.md),
  [`../vault-secrets-operator/README.md`](../vault-secrets-operator/README.md),
  [`../csi-provider/README.md`](../csi-provider/README.md),
  [`../terraform/README.md`](../terraform/README.md)
- Auth and secrets: [`../../auth/kubernetes/README.md`](../../auth/kubernetes/README.md),
  [`../../secrets/kv/README.md`](../../secrets/kv/README.md),
  [`../../secrets/database/README.md`](../../secrets/database/README.md),
  [`../../secrets/pki/README.md`](../../secrets/pki/README.md)
- Operations: [`../../operations/rekey/README.md`](../../operations/rekey/README.md)
- Use cases: [`../../use-cases/mid/M1.2-agent-injector-annotations.md`](../../use-cases/mid/M1.2-agent-injector-annotations.md)
