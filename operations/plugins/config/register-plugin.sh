#!/usr/bin/env bash
# plugins/config/register-plugin.sh — hash a plugin binary from plugin_directory
# and register it in the Vault plugin catalog under a pinned version.
#
# Read-only with respect to Vault data: it only writes one catalog entry.
# Replace every <PLACEHOLDER> before running. Requires a token holding the
# plugin-admin policy (policies/plugin-admin.hcl) in VAULT_TOKEN.
set -euo pipefail
: "${VAULT_ADDR:?export VAULT_ADDR=<VAULT_ADDR> first}"

PLUGIN_TYPE="secret"                  # secret | auth | database
PLUGIN_NAME="<plugin-name>"           # catalog name; also the default command
PLUGIN_VERSION="v1.0.0"               # semantic version pinned in the catalog
PLUGIN_DIR="/opt/vault/plugins"
PLUGIN_BINARY="${PLUGIN_DIR}/${PLUGIN_NAME}"

if [ ! -f "${PLUGIN_BINARY}" ]; then
  echo "binary not found: ${PLUGIN_BINARY}" >&2
  echo "install it first, e.g. install -o root -g vault -m 0750 <plugin-binary> ${PLUGIN_BINARY}" >&2
  exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
  PLUGIN_SHA256="$(sha256sum "${PLUGIN_BINARY}" | awk '{print $1}')"
elif command -v shasum >/dev/null 2>&1; then
  PLUGIN_SHA256="$(shasum -a 256 "${PLUGIN_BINARY}" | awk '{print $1}')"
else
  echo "need sha256sum or shasum to hash ${PLUGIN_BINARY}" >&2
  exit 1
fi

echo "registering ${PLUGIN_TYPE} plugin '${PLUGIN_NAME}' version ${PLUGIN_VERSION}"
vault plugin register \
  -sha256="${PLUGIN_SHA256}" \
  -version="${PLUGIN_VERSION}" \
  "${PLUGIN_TYPE}" "${PLUGIN_NAME}"

# Confirm the catalog entry. vault plugin info and vault plugin list only need
# read/sudo and list on sys/plugins/catalog/*; no secret values are printed.
vault plugin info "${PLUGIN_TYPE}" "${PLUGIN_NAME}"
vault plugin list "${PLUGIN_TYPE}"

echo
echo "Next steps (see ../README.md):"
echo "  vault secrets enable -path=<mount-path> -plugin-name=${PLUGIN_NAME} -version=${PLUGIN_VERSION} plugin"
echo "  vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h <mount-path>/"
