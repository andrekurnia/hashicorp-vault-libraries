#!/usr/bin/env bash
# operations/rekey/verify.sh — read-only checks for the rekey / root-token rotation example.
# Never prints secret values, unseal keys, recovery keys or root tokens: only key-ring status,
# automatic rotation policy, capabilities and token metadata. Never rekeys, rotates, generates
# tokens or writes anything.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Seal status =="
status_json="$(vault status -format=json 2>/dev/null || true)"
printf '%s\n' "$status_json" | grep -E '"(initialized|sealed|ha_enabled|version)"' || true
if ! printf '%s\n' "$status_json" | grep -q '"sealed": *false'; then
  echo "[FAIL] node is sealed or unreachable; unseal it before running key rotations"
  exit 1
fi

echo "== Storage encryption key status (vault operator key-status) =="
key_json="$(vault read -format=json sys/key-status 2>/dev/null || true)"
if [ -z "$key_json" ]; then
  echo "[FAIL] cannot read sys/key-status (token needs the rekey-operator policy)"
  exit 1
fi
printf '%s\n' "$key_json" | grep -E '"(term|install_time|encryptions)"' || true
if printf '%s\n' "$key_json" | grep -q '"term"'; then
  echo "[OK] key ring status readable (term is the current key number)"
else
  echo "[FAIL] sys/key-status returned no term; unexpected response"
  exit 1
fi

echo "== Automatic rotation policy (vault read sys/rotate/config) =="
rotate_cfg="$(vault read -format=json sys/rotate/config 2>/dev/null || true)"
if [ -z "$rotate_cfg" ]; then
  echo "[FAIL] cannot read sys/rotate/config (token needs the rekey-operator policy)"
  exit 1
fi
printf '%s\n' "$rotate_cfg" | grep -E '"(enabled|interval|max_operations)"' || true
if printf '%s\n' "$rotate_cfg" | grep -q '"interval"'; then
  echo "[OK] automatic key rotation policy readable"
else
  echo "[WARN] sys/rotate/config returned no interval field; review defaults"
fi

echo "== Rekey attempt status (read-only: GET sys/rekey/init, GET sys/rekey-recovery-key/init) =="
for path in sys/rekey/init sys/rekey-recovery-key/init; do
  attempt="$(vault read -format=json "$path" 2>/dev/null || true)"
  if [ -z "$attempt" ]; then
    printf '  %-32s -> not readable (insufficient permission or endpoint unavailable)\n' "$path"
    continue
  fi
  started="$(printf '%s\n' "$attempt" | grep -E '"started"' | head -n1 | sed -E 's/.*"started": *(true|false).*/\1/' || true)"
  printf '  %-32s -> started=%s (fields: progress, required, t, n omitted)\n' "$path" "${started:-unknown}"
done

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for the current token =="
for path in \
  sys/key-status \
  sys/rekey/init \
  sys/rekey/update \
  sys/rekey/verify \
  sys/rekey/backup \
  sys/rekey-recovery-key/init \
  sys/rekey-recovery-key/update \
  sys/rekey-recovery-key/verify \
  sys/rotate \
  sys/rotate/config \
  sys/seal-status \
  sys/generate-root/init; do
  printf '  %-36s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All rekey checks completed."
