#!/usr/bin/env bash
# config/kmip-setup.sh — configure the Vault Enterprise KMIP secrets engine
# demo (mount, listener config, scope, roles, optional ACL policies) on a
# cluster you own. Prints metadata only; never generates or prints credentials.
# Usage: export VAULT_ADDR, VAULT_TOKEN, KMIP_SERVER_HOSTNAME, VAULT_NODE_IP
# first, then: bash kmip-setup.sh
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<ROOT_TOKEN> first}"
: "${KMIP_SERVER_HOSTNAME:?export KMIP_SERVER_HOSTNAME=<KMIP_SERVER_HOSTNAME> first}"
: "${VAULT_NODE_IP:?export VAULT_NODE_IP=<VAULT_NODE_IP> first}"
cd "$(dirname "$0")"

# Enable the KMIP engine with explicit lease TTLs. KMIP issues no Vault leases,
# but the mount is tuned for consistency with every other engine in this library.
if ! vault secrets list -format=json | grep -q '"kmip/"'; then
  vault secrets enable -path=kmip -default-lease-ttl=1h -max-lease-ttl=24h kmip
fi
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h kmip/

# Listener configuration. Writing kmip/config for the first time makes Vault
# generate the legacy KMIP CA used by default for client certificates and for
# the listener's server certificate.
vault write kmip/config \
  listen_addrs="0.0.0.0:5696" \
  server_hostnames="$KMIP_SERVER_HOSTNAME" \
  server_ips="$VAULT_NODE_IP" \
  tls_ca_key_type=ec \
  tls_ca_key_bits=521 \
  tls_min_version=tls12 \
  default_tls_client_key_type=ec \
  default_tls_client_key_bits=521 \
  default_tls_client_ttl=24h

# Scope: an isolation boundary for keys, roles, and client certificates.
vault write -f kmip/scope/payments

# Application role: only the KMIP operations a payment service needs for
# symmetric keys. Client certificates issued for this role live 24h.
vault write kmip/scope/payments/role/app \
  tls_client_ttl=24h \
  operation_create=true \
  operation_get=true \
  operation_get_attributes=true \
  operation_get_attribute_list=true \
  operation_locate=true \
  operation_encrypt=true \
  operation_decrypt=true \
  operation_activate=true \
  operation_discover_versions=true \
  operation_query=true

# Break-glass admin role: every operation, short-lived client certificates.
vault write kmip/scope/payments/role/admin \
  operation_all=true \
  tls_client_ttl=24h

# Optional: write the ACL policies when the policies/ directory is present.
if [ -f ../policies/kmip-admin.hcl ]; then
  vault policy write kmip-admin ../policies/kmip-admin.hcl
fi
if [ -f ../policies/kmip-key-service.hcl ]; then
  vault policy write kmip-key-service ../policies/kmip-key-service.hcl
fi

# Show what was configured (metadata only, no key material or certificates).
vault list kmip/scope
vault list kmip/scope/payments/role
