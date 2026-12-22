#!/usr/bin/env bash
# operations/auto-unseal/verify.sh — read-only checks for the auto-unseal example.
# Never prints secret values: only seal type, status flags, leader addresses, token metadata
# and effective capabilities. Never unseals, seals, initials or writes anything.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Seal and HA status =="
status_json="$(vault status -format=json 2>/dev/null || true)"
printf '%s\n' "$status_json" | grep -E '"(initialized|sealed|type|migration|version)"' || true
if ! printf '%s\n' "$status_json" | grep -q '"sealed": *false'; then
  echo "[FAIL] node is sealed or unreachable; with auto-unseal check KMS access, then restart the process"
  exit 1
fi

seal_type="$(printf '%s\n' "$status_json" | grep -E '"type"' | head -n1 | sed -E 's/.*"type": *"([^"]+)".*/\1/' || true)"
case "$seal_type" in
  awskms|azurekeyvault|gcpckms)
    echo "[OK] node is unsealed with auto-unseal seal type: $seal_type"
    ;;
  *)
    echo "[FAIL] seal type is '${seal_type:-unknown}' (expected awskms, azurekeyvault or gcpckms)"
    exit 1
    ;;
esac

echo "== Seal status (vault read sys/seal-status, selected fields) =="
vault read -format=json sys/seal-status 2>/dev/null \
  | grep -E '"(initialized|sealed|type|migration|progress)"' || true

echo "== Health (vault read sys/health, selected fields) =="
health_json="$(vault read -format=json sys/health 2>/dev/null || true)"
printf '%s\n' "$health_json" | grep -E '"(initialized|sealed|standby|version)"' || true
if printf '%s\n' "$health_json" | grep -q '"standby": *true'; then
  echo "[OK] node is an unsealed standby"
elif printf '%s\n' "$health_json" | grep -q '"standby": *false'; then
  echo "[OK] node is the active node"
else
  echo "[FAIL] could not read sys/health (token needs the seal-status-reader policy)"
  exit 1
fi

echo "== Leader (vault read sys/leader, selected fields) =="
leader_json="$(vault read -format=json sys/leader 2>/dev/null || true)"
printf '%s\n' "$leader_json" | grep -E '"(ha_enabled|is_self|leader_address|leader_cluster_address)"' || true
if [ -z "$leader_json" ]; then
  echo "[FAIL] could not read sys/leader (token needs the seal-status-reader policy)"
  exit 1
fi
echo "[OK] leader information readable"

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in \
  sys/seal-status \
  sys/health \
  sys/leader \
  sys/seal \
  sys/step-down \
  sys/unseal \
  sys/rekey-recovery-key/init \
  sys/generate-root/init; do
  printf '  %-36s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All auto-unseal checks completed."
