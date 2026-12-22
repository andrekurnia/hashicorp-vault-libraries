#!/usr/bin/env bash
# secrets/transit/verify.sh — read-only checks for the Transit folder.
# Never prints plaintext, ciphertext or key material: only mount config, key metadata,
# key names, policy names and token capabilities.
# Performs no encrypt/decrypt/rotate/delete calls (no writes of any kind).
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

KEY_FIELDS='^(type|derived|convergent_encryption|deletion_allowed|exportable|allow_plaintext_backup|latest_version|min_available_version|min_decryption_version|min_encryption_version|supports_encryption|supports_decryption|supports_signing|supports_derivation|auto_rotate_period)\b'

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version|ha_enabled)"' || true

echo "== Policies present =="
for p in transit-app transit-key-admin transit-datakey; do
  if vault policy list | grep -qx "$p"; then
    echo "[OK] policy $p exists"
  else
    echo "[FAIL] policy $p missing"; exit 1
  fi
done

echo "== Transit mount =="
if vault secrets list -format=json | grep -q '"transit/"'; then
  echo "[OK] transit/ mount present"
else
  echo "[FAIL] transit/ mount missing"; exit 1
fi
vault secrets list -detailed | awk 'NR==1 || /^transit\//'

echo "== Key metadata only (no key material, no ciphertext) =="
for k in orders payments signing-key; do
  if vault read "transit/keys/$k" >/dev/null 2>&1; then
    echo "[OK] key $k exists"
    echo "  -- $k"
    vault read "transit/keys/$k" | grep -E "$KEY_FIELDS" | sed 's/^/  /' || true
  else
    echo "[FAIL] key $k missing"
    if [ "$k" = "orders" ]; then exit 1; fi
  fi
done

echo "== Key names on the mount =="
if vault list -format=json transit/keys >/dev/null 2>&1; then
  vault list -format=json transit/keys
else
  echo "[FAIL] transit/keys not listable"; exit 1
fi

echo "== Current token (lookup-self) =="
vault token lookup -format=json \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type)"' || true

echo "== Capability probes for current token =="
for path in transit/encrypt/orders transit/decrypt/orders transit/rewrap/orders transit/hmac/orders transit/keys/orders transit/keys/orders/rotate transit/keys/orders/config transit/datakey/plaintext/orders; do
  printf '  %-34s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "All secrets/transit checks completed."
