#!/usr/bin/env bash
# agent-injector/verify.sh — read-only checks for the agent-injector example.
# Never prints secret values: only Vault status, policy paths, auth role settings,
# KV metadata and Kubernetes pod annotations/container names. It never runs
# `kubectl exec` and never reads /vault/secrets.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${K8S_NS:?export K8S_NS=<K8S_NS> first}"
POLICY="${POLICY:-app-secrets}"
ROLE="${ROLE:-app}"
APP_LABEL="${APP_LABEL:-app=app}"

if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policy $POLICY (paths and capabilities only) =="
if vault policy list | grep -qx "$POLICY"; then
  echo "[OK] policy $POLICY exists"
  vault policy read "$POLICY" | grep -E '^(path|  capabilities)' || true
else
  echo "[FAIL] policy $POLICY missing"
  exit 1
fi

echo "== Kubernetes auth mount, role and config (no tokens or JWTs printed) =="
if vault auth list -format=json | grep -q '"kubernetes/"'; then
  echo "[OK] kubernetes/ auth mount present"
else
  echo "[FAIL] kubernetes/ auth mount missing"
  exit 1
fi
if ! vault read "auth/kubernetes/role/$ROLE" >/dev/null 2>&1; then
  echo "[FAIL] kubernetes auth role $ROLE missing"
  exit 1
fi
vault read -format=json "auth/kubernetes/role/$ROLE" \
  | grep -E '"(bound_service_account_names|bound_service_account_namespaces|token_policies|token_ttl|token_max_ttl|token_num_uses)"' || true
vault read -format=json auth/kubernetes/config \
  | grep -E '"(kubernetes_host|issuer|disable_local_ca_jwt)"' || true

echo "== KV v2 metadata only (no values) =="
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== Kubernetes: injector pod, annotated app pod, containers (metadata only) =="
if ! command -v kubectl >/dev/null 2>&1; then
  echo "[SKIP] kubectl not installed; skipping cluster checks."
else
  if ! kubectl get namespace "$K8S_NS" >/dev/null 2>&1; then
    echo "[SKIP] namespace $K8S_NS not found in the current kubeconfig context."
  else
    echo "[OK] namespace $K8S_NS exists"
    kubectl --namespace "$K8S_NS" get pods -l app.kubernetes.io/name=vault-agent-injector -o wide 2>/dev/null \
      || echo "[WARN] no injector pod labelled app.kubernetes.io/name=vault-agent-injector in $K8S_NS"
    POD="$(kubectl --namespace "$K8S_NS" get pods -l "$APP_LABEL" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
    if [ -z "$POD" ]; then
      echo "[SKIP] no pod matching $APP_LABEL in $K8S_NS"
    else
      echo "[OK] pod $POD"
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  phase={.status.phase}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  inject={.metadata.annotations.vault\.hashicorp\.com/agent-inject}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  role={.metadata.annotations.vault\.hashicorp\.com/role}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  auth-path={.metadata.annotations.vault\.hashicorp\.com/auth-path}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  secret-db-creds={.metadata.annotations.vault\.hashicorp\.com/agent-inject-secret-db-creds}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  secret-app-config={.metadata.annotations.vault\.hashicorp\.com/agent-inject-secret-app-config}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  initContainers={range .spec.initContainers[*]}{.name}{" "}{end}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  containers={range .spec.containers[*]}{.name}{" "}{end}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get pod "$POD" \
        -o jsonpath='  ready={range .status.containerStatuses[*]}{.name}{"="}{.ready}{" "}{end}{"\n"}' || true
      echo "Expect: vault-agent-init as init container, vault-agent sidecar ready, annotations set."
      echo "An empty secret-db-creds value is expected in the lab, where the copy of the manifest"
      echo "omits it because the dev server has no database secrets engine."
    fi
  fi
fi

echo "All agent-injector checks completed."
