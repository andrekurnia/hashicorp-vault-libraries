#!/usr/bin/env bash
# operations/audit/verify.sh — read-only checks for the audit device example.
# Never prints secret values, tokens or audit log contents: only node status, audit device
# metadata (type, description, destination paths/options), token metadata and effective
# capabilities. Never enables, disables, rotates or writes anything.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Seal status =="
status_json="$(vault status -format=json 2>/dev/null || true)"
printf '%s\n' "$status_json" | grep -E '"(initialized|sealed|version)"' || true
if ! printf '%s\n' "$status_json" | grep -q '"sealed": *false'; then
  echo "[FAIL] node is sealed or unreachable; audit logging cannot be verified"
  exit 1
fi

echo "== Enabled audit devices (vault audit list, selected metadata only) =="
audit_json="$(vault audit list -format=json 2>/dev/null || true)"
if [ -z "$audit_json" ]; then
  echo "[FAIL] cannot list audit devices (token needs read + sudo on sys/audit, see policies/audit-admin.hcl)"
  exit 1
fi
printf '%s\n' "$audit_json" \
  | grep -E '"(type|description|file_path|mode|address|socket_type|tag|facility|hmac_accessor|elide_list_responses|log_raw|prefix|format)"' \
  | sed -E 's/^[[:space:]]+/  /' || true

device_count="$(printf '%s\n' "$audit_json" | grep -cE '"type": *"[a-z]+"' || true)"
if [ "$device_count" -eq 0 ]; then
  echo "[FAIL] no audit devices are enabled; Vault is not recording requests"
  exit 1
elif [ "$device_count" -eq 1 ]; then
  echo "[WARN] only 1 audit device enabled; enable a second device of a different type (syslog or socket) so a single destination failure cannot block requests"
else
  echo "[OK] $device_count audit devices enabled"
fi

if printf '%s\n' "$audit_json" | grep -q '"log_raw": *"true"'; then
  echo "[WARN] a device has log_raw=true; request and response values are stored unhashed"
fi

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in \
  sys/audit \
  sys/audit/file \
  sys/audit/syslog \
  sys/audit/socket \
  sys/audit-hash/file \
  sys/audit-hash/syslog \
  sys/health; do
  printf '  %-32s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All audit checks completed."
