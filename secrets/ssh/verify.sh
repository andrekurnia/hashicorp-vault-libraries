#!/usr/bin/env bash
# ssh/verify.sh — read-only checks for the ssh example.
# Never prints secret values: only status, metadata, TTLs and token metadata.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; nothing to verify."
  exit 0
fi

echo "== Vault status =="
vault status -format=json | grep -E '"(initialized|sealed|version)"' || true

echo "== Policies =="
for policy in ssh-client-signer-app ssh-otp-app; do
  if vault policy read "$policy" >/dev/null 2>&1; then
    echo "[OK] policy $policy exists"
    vault policy read "$policy" | grep -E '^path |capabilities' || true
  else
    echo "[FAIL] policy $policy missing (run examples/basic/README.md Step 3)"
  fi
done

echo "== SSH secrets engine mounts =="
for mount in ssh-client-signer/ ssh-otp/; do
  if vault secrets list -format=json | grep -q "\"$mount\""; then
    echo "[OK] $mount mount present"
  else
    echo "[FAIL] $mount mount missing"
    exit 1
  fi
done
vault secrets list -detailed | awk 'NR==1 || /^ssh-(client-signer|otp)\//'

echo "== CA-mode role (linux-admins) =="
if vault read -format=json ssh-client-signer/roles/linux-admins >/dev/null 2>&1; then
  echo "[OK] ssh-client-signer/roles/linux-admins exists"
  vault read -format=json ssh-client-signer/roles/linux-admins \
    | grep -E '"(key_type|ttl|max_ttl|allowed_users|allow_user_certificates|default_user|algorithm_signer)"' || true
else
  echo "[INFO] ssh-client-signer/roles/linux-admins not created yet (see examples/basic/README.md Step 5)"
fi

echo "== OTP-mode role (linux-otp) =="
if vault read -format=json ssh-otp/roles/linux-otp >/dev/null 2>&1; then
  echo "[OK] ssh-otp/roles/linux-otp exists"
  vault read -format=json ssh-otp/roles/linux-otp \
    | grep -E '"(key_type|ttl|max_ttl|default_user|allowed_users|cidr_list|port)"' || true
else
  echo "[INFO] ssh-otp/roles/linux-otp not created yet (see examples/basic/README.md Step 7)"
fi

echo "-- roles in mounts --"
vault list ssh-client-signer/roles 2>/dev/null || true
vault list ssh-otp/roles 2>/dev/null || true

echo "== CA public key (public material only) =="
if vault read -field=public_key ssh-client-signer/config/ca >/dev/null 2>&1; then
  echo "[OK] CA signing key configured (public key prefix shown below)"
  vault read -field=public_key ssh-client-signer/config/ca \
    | awk 'NR==1 {print "  " $1 " " substr($2,1,16) "..."}'
else
  echo "[INFO] ssh-client-signer/config/ca not generated yet (see examples/basic/README.md Step 5)"
fi

echo "== Capability probes for current token =="
for path in \
  ssh-client-signer/sign/linux-admins \
  ssh-client-signer/config/ca \
  ssh-otp/creds/linux-otp \
  ssh-otp/roles/linux-otp; do
  printf '  %-36s -> %s\n' "$path" "$(vault token capabilities "$path")"
done

echo "== Current token metadata =="
vault token lookup -format=json | grep -E '"(display_name|policies|ttl|renewable)"' || true

echo "All ssh checks completed."
