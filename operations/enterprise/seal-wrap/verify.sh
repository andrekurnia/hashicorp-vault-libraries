#!/usr/bin/env bash
# seal-wrap/verify.sh — read-only checks for the Vault Enterprise seal-wrap example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi
# Vault Enterprise seal wrap + HSM verification. Every check below is a GET/read
# or a capability probe. It NEVER starts a rewrap, submits rekey shares, reads
# recovery keys, reads unseal keys, or touches HSM key material. Point VAULT_ADDR
# at an HSM-sealed Vault Enterprise Plus cluster; the token needs read access to
# sys/seal-status, sys/mounts, and (with sudo) sys/sealwrap/rewrap.

echo "== Health and version =="
vault status -format=json 2>/dev/null \
  | grep -E '"(initialized|sealed|version|cluster_name|type)"' || true

echo "== License feature check (needs VAULT_TOKEN) =="
if [ -n "${VAULT_TOKEN:-}" ]; then
  if vault read -format=json sys/license/status 2>/dev/null | grep -qi 'seal'; then
    echo "[OK] license response mentions seal wrap / HSM entitlement"
  else
    echo "[WARN] could not confirm HSM seal wrap entitlement in license features (token may lack access or license is not Plus/HSM)"
  fi
else
  echo "[SKIP] VAULT_TOKEN not set; skipping authenticated license check"
fi

echo "== Seal status (sys/seal-status) =="
SEAL_JSON="$(vault read -format=json sys/seal-status 2>/dev/null || true)"
if [ -z "$SEAL_JSON" ]; then
  echo "[FAIL] could not read sys/seal-status"
  exit 1
fi
printf '%s\n' "$SEAL_JSON" \
  | grep -E '"(type|initialized|sealed|recovery_seal|n|t|version)"' || true

if printf '%s\n' "$SEAL_JSON" | grep -Eq '"type"[[:space:]]*:[[:space:]]*"pkcs11"'; then
  echo "[OK] seal type is pkcs11 (HSM auto-unseal)"
elif printf '%s\n' "$SEAL_JSON" | grep -Eq '"type"[[:space:]]*:[[:space:]]*"shamir"'; then
  echo "[WARN] seal type is shamir; PKCS#11 auto-unseal, recovery keys, and seal wrap are not active on this cluster"
else
  echo "[WARN] seal type is not pkcs11; confirm which auto-unseal seal this cluster uses"
fi

if printf '%s\n' "$SEAL_JSON" | grep -Eq '"sealed"[[:space:]]*:[[:space:]]*false'; then
  echo "[OK] cluster is unsealed"
else
  echo "[WARN] cluster reports sealed=true (or field missing); unseal it before relying on other checks"
fi

if printf '%s\n' "$SEAL_JSON" | grep -Eq '"recovery_seal"[[:space:]]*:[[:space:]]*true'; then
  echo "[OK] recovery_seal=true (recovery keys, not unseal keys, authorize recovery operations)"
else
  echo "[WARN] recovery_seal is not true; rekey -target=recovery does not apply to this seal"
fi

echo "== Mounts with seal_wrap (vault secrets list -detailed) =="
# Table output: print the header plus the path and plugin of every mount row
# that contains "true" in any boolean column; the exact seal_wrap count is
# derived from the JSON of sys/mounts afterwards.
vault secrets list -detailed 2>/dev/null | awk 'NR==1 {print $1, $2; next} /true/ {print $1, $2}' || true
MOUNTS_JSON="$(vault read -format=json sys/mounts 2>/dev/null || true)"
if [ -n "$MOUNTS_JSON" ]; then
  WRAPPED_COUNT="$(printf '%s\n' "$MOUNTS_JSON" | grep -o '"seal_wrap": *true' | wc -l | tr -d ' ')"
  if [ "${WRAPPED_COUNT:-0}" -gt 0 ]; then
    echo "[OK] ${WRAPPED_COUNT} mount(s) report seal_wrap=true"
  else
    echo "[WARN] no mount reports seal_wrap=true (only core CSPs are always wrapped; mount a backend with options.seal_wrap = \"true\")"
  fi
else
  echo "[WARN] could not read sys/mounts with the current token"
fi

echo "== Rewrap status (sys/sealwrap/rewrap, restricted read) =="
REWRAP_JSON="$(vault read -format=json sys/sealwrap/rewrap 2>/dev/null || true)"
if [ -z "$REWRAP_JSON" ]; then
  echo "[SKIP] cannot read sys/sealwrap/rewrap (token lacks sudo on the exact path, or endpoint absent on this version)"
else
  printf '%s\n' "$REWRAP_JSON" \
    | grep -E '"(is_running|failed|processed|succeeded)"' || true
  if printf '%s\n' "$REWRAP_JSON" | grep -Eq '"is_running"[[:space:]]*:[[:space:]]*true'; then
    echo "[WARN] a seal rewrap is currently running; re-check until is_running is false"
  else
    echo "[OK] no rewrap is currently running"
  fi
  if printf '%s\n' "$REWRAP_JSON" | grep -Eq '"failed"[[:space:]]*:[[:space:]]*[1-9]'; then
    echo "[WARN] entries.failed is non-zero; check default_key_label/default_hmac_key_label and HSM key availability"
  else
    echo "[OK] entries.failed is zero (or no rewrap has run yet)"
  fi
fi

if [ -n "${VAULT_TOKEN:-}" ]; then
  echo "== Capability probe for current token (informational) =="
  for path in \
    sys/seal-status \
    sys/mounts/kv-sealed \
    sys/sealwrap/rewrap \
    sys/rekey-recovery-key/init \
    sys/rekey-recovery-key/update \
    sys/rekey-recovery-key/verify \
    sys/rekey/recovery-key-backup
  do
    caps="$(vault token capabilities "$path" 2>/dev/null || echo unknown)"
    printf '  %-44s -> %s\n' "$path" "$caps"
  done
fi

echo "All vault-enterprise seal-wrap checks completed."
