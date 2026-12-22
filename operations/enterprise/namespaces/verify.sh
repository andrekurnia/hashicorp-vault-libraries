#!/usr/bin/env bash
# namespaces/verify.sh — read-only checks for the namespaces example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi
# Vault Enterprise namespaces: every check below is a GET/read/list or a
# capability probe. It never writes, deletes, or prints passwords, tokens,
# secret IDs, or secret values.
#
# Usage:
#   bash verify.sh [tenant]          # run from the root namespace (VAULT_NAMESPACE unset)
#   VAULT_NAMESPACE=tenant-a bash verify.sh
# The tenant defaults to $TENANT or "tenant-a".

ROOT_CONTEXT=1
if [ -n "${VAULT_NAMESPACE:-}" ]; then
  ROOT_CONTEXT=0
  TENANT="${VAULT_NAMESPACE%/}"
else
  TENANT="${1:-${TENANT:-tenant-a}}"
  TENANT="${TENANT%/}"
fi
echo "== Context =="
echo "  VAULT_ADDR      : $VAULT_ADDR"
echo "  VAULT_NAMESPACE : ${VAULT_NAMESPACE:-<root>}"
echo "  tenant in scope : $TENANT"

echo "== Health and version =="
vault status -format=json | grep -E '"(initialized|sealed|version|cluster_name)"' || true

echo "== License feature check (needs VAULT_TOKEN) =="
if [ -n "${VAULT_TOKEN:-}" ]; then
  if vault read -format=json sys/license/status 2>/dev/null | grep -q '"Namespaces"'; then
    echo "[OK] license lists Namespaces"
  else
    echo "[WARN] could not confirm Namespaces in license features (token may lack access)"
  fi
else
  echo "[SKIP] VAULT_TOKEN not set; skipping authenticated checks"
fi

if [ "$ROOT_CONTEXT" -eq 1 ]; then
  echo "== Namespace tree (root namespace view) =="
  vault namespace list || true
  LOOKUP_JSON="$(vault namespace lookup "${TENANT}/" -format=json 2>/dev/null || true)"
  if [ -n "$LOOKUP_JSON" ]; then
    echo "[OK] namespace ${TENANT}/ exists"
    # Print only identifying metadata; never secret data.
    printf '%s\n' "$LOOKUP_JSON" | grep -E '"(path|id|owner|environment|custom_metadata)"' || true
  else
    echo "[FAIL] namespace ${TENANT}/ not found"
    exit 1
  fi

  echo "== Quotas targeting ${TENANT}/ (root namespace) =="
  if vault list -format=json sys/quotas/rate-limit 2>/dev/null | grep -q "\"${TENANT}-rate\""; then
    echo "[OK] rate-limit quota ${TENANT}-rate exists"
    vault read -format=json "sys/quotas/rate-limit/${TENANT}-rate" 2>/dev/null \
      | grep -E '"(path|rate|interval|block_interval|inheritable)"' || true
  else
    echo "[WARN] rate-limit quota ${TENANT}-rate not listed"
  fi
  if vault list -format=json sys/quotas/lease-count 2>/dev/null | grep -q "\"${TENANT}-leases\""; then
    echo "[OK] lease-count quota ${TENANT}-leases exists"
    vault read -format=json "sys/quotas/lease-count/${TENANT}-leases" 2>/dev/null \
      | grep -E '"(path|max_leases|inheritable)"' || true
  else
    echo "[WARN] lease-count quota ${TENANT}-leases not listed"
  fi
else
  echo "[SKIP] root-namespace checks (namespace list, lookup, quotas) skipped inside a namespace"
fi

echo "== Mounts inside ${TENANT}/ (metadata only) =="
if VAULT_NAMESPACE="$TENANT" vault secrets list -detailed 2>/dev/null | awk 'NR==1 || /^secret\//'; then
  :
else
  echo "[WARN] could not list mounts in ${TENANT}/ (check token and namespace)"
fi

echo "== Policies inside ${TENANT}/ =="
POLICY_LIST="$(VAULT_NAMESPACE="$TENANT" vault policy list 2>/dev/null || true)"
for p in tenant-admin tenant-app; do
  if printf '%s\n' "$POLICY_LIST" | grep -qx "$p"; then
    echo "[OK] policy $p exists in ${TENANT}/"
  else
    echo "[FAIL] policy $p missing in ${TENANT}/"
  fi
done

echo "== Capability probes (informational; current token, current namespace) =="
for path in secret/data/app/config secret/metadata/app; do
  caps="$(VAULT_NAMESPACE="$TENANT" vault token capabilities "$path" 2>/dev/null || echo unknown)"
  printf '  [%s] %-34s -> %s\n' "$TENANT" "$path" "$caps"
done
if [ "$ROOT_CONTEXT" -eq 1 ] && [ -n "${VAULT_TOKEN:-}" ]; then
  for path in sys/namespaces "${TENANT}/secret/data/app/config"; do
    caps="$(vault token capabilities "$path" 2>/dev/null || echo unknown)"
    printf '  [root] %-34s -> %s\n' "$path" "$caps"
  done
fi

echo "All vault-enterprise namespaces checks completed."
