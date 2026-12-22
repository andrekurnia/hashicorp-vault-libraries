#!/usr/bin/env bash
# csi-provider/verify.sh — read-only checks for the csi-provider example.
# Never prints secret values: Vault reads (status, policy paths, auth role config, KV
# metadata), SecretProviderClass configuration (provider, roleName, object paths and
# secretKeys — these are configuration, not values), pod/volume wiring, and the KEY NAMES
# of the optional synced Kubernetes Secret only. No kubectl exec, no file contents.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${K8S_NS:?export K8S_NS=<K8S_NS> first}"
POLICY="${POLICY:-app-secrets}"
ROLE="${ROLE:-app}"
SPC="${SPC:-vault-app}"
DEPLOYMENT="${DEPLOYMENT:-app}"
SYNC_SECRET="${SYNC_SECRET:-app-config-sync}"
DRIVER_NS="${DRIVER_NS:-kube-system}"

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

echo "== Optional engines (only needed if the SecretProviderClass requests them) =="
if vault secrets list -format=json | grep -q '"database/"'; then
  echo "[OK] database/ mount present"
  vault read -format=json database/roles/app \
    | grep -E '"(db_name|default_ttl|max_ttl)"' || true
else
  echo "[INFO] database/ mount not enabled; the db-creds object is optional in this lab."
fi
if vault secrets list -format=json | grep -q '"pki_int/"'; then
  echo "[OK] pki_int/ mount present"
  vault read -format=json pki_int/roles/web-role \
    | grep -E '"(allowed_domains|allow_subdomains|ttl|max_ttl|key_type)"' || true
else
  echo "[INFO] pki_int/ mount not enabled; the web-cert object is optional in this lab."
fi

echo "== Kubernetes: Secrets Store CSI Driver, Vault provider and workload wiring =="
if ! command -v kubectl >/dev/null 2>&1; then
  echo "[SKIP] kubectl not installed; skipping cluster checks."
else
  if kubectl get csidriver secrets-store.csi.k8s.io >/dev/null 2>&1; then
    echo "[OK] CSIDriver secrets-store.csi.k8s.io registered"
  else
    echo "[FAIL] CSIDriver secrets-store.csi.k8s.io not found (Secrets Store CSI Driver not installed)"
  fi

  echo "-- driver pods in $DRIVER_NS (labels only)"
  kubectl --namespace "$DRIVER_NS" get pods -l app=secrets-store.csi-driver -o wide 2>/dev/null \
    || echo "  [SKIP] driver pods not found in $DRIVER_NS"

  if ! kubectl get namespace "$K8S_NS" >/dev/null 2>&1; then
    echo "[SKIP] namespace $K8S_NS not found in the current kubeconfig context"
  else
    echo "-- vault-csi-provider DaemonSet pods in $K8S_NS (labels only)"
    kubectl --namespace "$K8S_NS" get pods -l app.kubernetes.io/name=vault-csi-provider -o wide 2>/dev/null \
      || echo "  [SKIP] vault-csi-provider pods not found (Vault Helm csi.enabled=true not installed here?)"

    echo "-- SecretProviderClass $SPC configuration (paths and keys, never values)"
    if kubectl --namespace "$K8S_NS" get secretproviderclass "$SPC" >/dev/null 2>&1; then
      echo "[OK] SecretProviderClass $SPC exists"
      kubectl --namespace "$K8S_NS" get secretproviderclass "$SPC" \
        -o jsonpath='  provider={.spec.provider}{"  roleName="}{.spec.parameters.roleName}{"  vaultKubernetesMountPath="}{.spec.parameters.vaultKubernetesMountPath}{"  filePermission="}{.spec.parameters.filePermission}{"\n"}'
      echo "  objects requested from Vault:"
      kubectl --namespace "$K8S_NS" get secretproviderclass "$SPC" \
        -o jsonpath='{.spec.parameters.objects}' | sed 's/^/    /'
      echo "  secretObjects (synced Kubernetes Secrets, names and keys only):"
      kubectl --namespace "$K8S_NS" get secretproviderclass "$SPC" \
        -o jsonpath='{range .spec.secretObjects[*]}    {.secretName}{" type="}{.type}{" keys="}{range .data[*]}{.key}{" "}{end}{"\n"}{end}'
    else
      echo "[FAIL] SecretProviderClass $SPC missing in namespace $K8S_NS"
      exit 1
    fi

    echo "-- Deployment $DEPLOYMENT volume wiring"
    if kubectl --namespace "$K8S_NS" get deployment "$DEPLOYMENT" >/dev/null 2>&1; then
      kubectl --namespace "$K8S_NS" get deployment "$DEPLOYMENT" \
        -o jsonpath='  serviceAccountName={.spec.template.spec.serviceAccountName}{"\n"}'
      kubectl --namespace "$K8S_NS" get deployment "$DEPLOYMENT" \
        -o jsonpath='  labels: secrets-store.csi.k8s.io/used={.spec.template.metadata.labels.secrets-store\.csi\.k8s\.io/used}{"\n"}' || true
      kubectl --namespace "$K8S_NS" get deployment "$DEPLOYMENT" \
        -o jsonpath='{range .spec.template.spec.volumes[?(@.csi)]}  csi volume={.name}{" driver="}{.csi.driver}{" readOnly="}{.csi.readOnly}{" secretProviderClass="}{.csi.volumeAttributes.secretProviderClass}{"\n"}{end}'
      kubectl --namespace "$K8S_NS" get deployment "$DEPLOYMENT" \
        -o jsonpath='{range .spec.template.spec.containers[*]}  container={.name}{" image="}{.image}{"\n"}{end}'
    else
      echo "[SKIP] deployment $DEPLOYMENT not found in namespace $K8S_NS"
    fi

    echo "-- app pods (ready/phase only; pods stay in ContainerCreating until the mount succeeds)"
    kubectl --namespace "$K8S_NS" get pods -l app=app \
      -o jsonpath='{range .items[*]}  {.metadata.name}{" phase="}{.status.phase}{" ready="}{range .status.containerStatuses[*]}{.ready}{" "}{end}{"\n"}{end}' 2>/dev/null \
      || echo "  [SKIP] no pods with label app=app in namespace $K8S_NS"

    echo "-- synced Kubernetes Secret $SYNC_SECRET (type and key NAMES only, values never printed)"
    if kubectl --namespace "$K8S_NS" get secret "$SYNC_SECRET" >/dev/null 2>&1; then
      kubectl --namespace "$K8S_NS" get secret "$SYNC_SECRET" \
        -o jsonpath='  [OK] {.metadata.name}{" type="}{.type}{" keys="}{range $k, $v := .data}{$k}{" "}{end}{"\n"}'
    else
      echo "  [SKIP] secret/$SYNC_SECRET not found (objects not mounted yet, or syncSecret.enabled=false on the driver)"
    fi
  fi
fi

echo "All csi-provider checks completed."
