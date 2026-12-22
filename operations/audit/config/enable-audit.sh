#!/usr/bin/env bash
# operations/audit/config/enable-audit.sh — enable the baseline audit devices on a cluster.
# Run once against the active node with a token holding the audit-admin policy
# (policies/audit-admin.hcl). Enabling requires sudo on sys/audit/*, which that policy carries.
# The script only enables devices and prints the resulting configuration; it never reads or
# prints audit log contents and never handles tokens.
#
# Baseline (see ../README.md):
#   file/    local JSON-lines file, mode 0600, rotated by SIGHUP / logrotate
#   syslog/  second device of a different type; facility AUTH by default
#   socket/  optional third device shipping to a remote collector; enabled only when
#            SOCKET_ADDRESS is set (for example "collector.example.internal:9100")
#
# Enabling is one-shot: a second run fails with "path already in use". Disable a device first
# (`vault audit disable file/`) to change its options, remembering that re-enabling creates a
# new hash key.
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=https://<ACTIVE_NODE_HOSTNAME>:8200 first}"
: "${VAULT_TOKEN:?export VAULT_TOKEN=<AUDIT_ADMIN_TOKEN> first (audit-admin policy)}"
: "${AUDIT_LOG_FILE:=/var/log/vault/audit.log}"
: "${SYSLOG_TAG:=vault}"
: "${SYSLOG_FACILITY:=AUTH}"

if ! command -v vault >/dev/null 2>&1; then
  echo "vault CLI not found in PATH" >&2
  exit 1
fi

echo "== Enabling file device (path: file/) =="
# file_path must be on local storage of every node that can serve requests; mode 0600 and
# owner vault. Executable mode bits are rejected by Vault; "0000" would leave an existing
# file's permissions untouched.
vault audit enable -path=file file \
  file_path="${AUDIT_LOG_FILE}" \
  mode="0600" \
  hmac_accessor=false \
  elide_list_responses=true

echo "== Enabling syslog device (path: syslog/) =="
# tag prefixes every message; facility must be accepted by the local syslog daemon (AUTH is a
# common choice; check journald/rsyslog configuration for the host).
vault audit enable -path=syslog syslog \
  tag="${SYSLOG_TAG}" \
  facility="${SYSLOG_FACILITY}" \
  hmac_accessor=false \
  elide_list_responses=true

if [ -n "${SOCKET_ADDRESS:-}" ]; then
  echo "== Enabling socket device (path: socket/) =="
  # write_timeout bounds how long Vault waits on the collector before counting a failure;
  # with at least one other healthy device the request still proceeds.
  vault audit enable -path=socket socket \
    address="${SOCKET_ADDRESS}" \
    socket_type="${SOCKET_TYPE:-tcp}" \
    write_timeout="${SOCKET_WRITE_TIMEOUT:-2s}" \
    hmac_accessor=false \
    elide_list_responses=true
fi

echo "== Enabled audit devices =="
vault audit list -detailed
