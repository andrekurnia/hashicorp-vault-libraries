#!/usr/bin/env bash
# vault-secrets-operator/verify.sh — read-only checks for the vault-secrets-operator example.
# Never prints secret values: Vault reads (status, policy paths, auth role config, KV and
# PKI metadata), Kubernetes custom-resource conditions, and the KEY NAMES of destination
# Secrets only.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${K8S_NS:?export K8S_NS=<K8S_NS> first}"
POLICY="${POLICY:-app-secrets}"
ROLE="${ROLE:-app}"
OPERATOR_NS="${OPERATOR_NS:-vault-secrets-operator}"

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

echo "== Kubernetes auth mount and role $ROLE (no tokens printed) =="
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

echo "== KV v2 metadata only (no values) =="
vault kv metadata get -format=json secret/app/config \
  | grep -E '"(current_version|created_time|updated_time|max_versions|delete_version_after)"' || true

echo "== PKI mount pki_int and role web-role (configuration only) =="
if vault secrets list -format=json | grep -q '"pki_int/"'; then
  echo "[OK] pki_int/ mount present"
  vault read -format=json pki_int/roles/web-role \
    | grep -E '"(allowed_domains|allow_subdomains|ttl|max_ttl|key_type)"' || true
else
  echo "[SKIP] pki_int/ mount not enabled (VaultPKISecret checks skipped)"
fi

echo "== Database secrets engine (optional, for VaultDynamicSecret) =="
if vault secrets list -format=json | grep -q '"database/"'; then
  echo "[OK] database/ mount present"
  vault read -format=json database/roles/app \
    | grep -E '"(db_name|default_ttl|max_ttl)"' || true
else
  echo "[INFO] database/ mount not enabled; VaultDynamicSecret is optional in this lab."
fi

echo "== Kubernetes: operator pod and VSO custom resources (conditions only) =="
if ! command -v kubectl >/dev/null 2>&1; then
  echo "[SKIP] kubectl not installed; skipping cluster checks."
else
  if kubectl get namespace "$OPERATOR_NS" >/dev/null 2>&1; then
    echo "[OK] operator namespace $OPERATOR_NS exists"
    kubectl --namespace "$OPERATOR_NS" get pods -o wide || true
  else
    echo "[SKIP] operator namespace $OPERATOR_NS not found in the current kubeconfig context"
  fi
  if ! kubectl get namespace "$K8S_NS" >/dev/null 2>&1; then
    echo "[SKIP] namespace $K8S_NS not found in the current kubeconfig context"
  else
    for crd in vaultconnections vaultauths vaultstaticsecrets vaultdynamicsecrets vaultpkisecrets; do
      echo "-- $crd"
      kubectl --namespace "$K8S_NS" get "$crd" \
        -o jsonpath='{range .items[*]}{"  "}{.metadata.name}{" ready="}{.status.conditions[?(@.type=="Ready")].status}{" synced="}{.status.conditions[?(@.type=="SecretSynced")].status}{" healthy="}{.status.conditions[?(@.type=="Healthy")].status}{"\n"}{end}' 2>/dev/null \
        || echo "  [SKIP] $crd not available (CRD missing or operator not installed)"
    done

    echo "== Destination Secrets: type and key NAMES only (values never printed) =="
    for secret in app-secret web-tls app-db-creds; do
      if kubectl --namespace "$K8S_NS" get secret "$secret" >/dev/null 2>&1; then
        kubectl --namespace "$K8S_NS" get secret "$secret" \
          -o jsonpath='  [OK] {.metadata.name}{" type="}{.type}{" keys="}{range $k, $v := .data}{$k}{" "}{end}{"\n"}'
      else
        echo "  [SKIP] secret/$secret not found (not applied, or not synced yet)"
      fi
    done
  fi
fi

echo "All vault-secrets-operator checks completed."
