#!/usr/bin/env bash
# operations/snapshot-restore/config/raft-snapshot.sh — take one Raft snapshot, verify it,
# encrypt it at rest and prune local copies older than KEEP_DAYS.
# Intended to be run by raft-snapshot.service (triggered by raft-snapshot.timer).
#
# Required environment (systemd EnvironmentFile, root-only 0600):
#   VAULT_ADDR       https://<ACTIVE_OR_LOAD_BALANCER>:8200
#   VAULT_TOKEN      short-lived token carrying policies/snapshot-operator.hcl
#   SNAPSHOT_DIR     local directory for encrypted archives, e.g. /var/backups/vault
#   AGE_RECIPIENT    age public key of the backup custodian (age1... or ssh-ed25519 ...)
# Optional:
#   KEEP_DAYS        local retention in days (default 14)
#   VAULT_CLIENT_TIMEOUT  CLI timeout for large snapshots (default 10m)
#
# Never hardcode the token here. Never leave the plaintext .snap file on disk: it is removed
# on exit, success or failure.
set -euo pipefail

: "${VAULT_ADDR:?set VAULT_ADDR (https://<VAULT_ADDR>:8200)}"
: "${VAULT_TOKEN:?set VAULT_TOKEN (short-lived snapshot-operator token)}"
: "${SNAPSHOT_DIR:?set SNAPSHOT_DIR (e.g. /var/backups/vault)}"
: "${AGE_RECIPIENT:?set AGE_RECIPIENT (age public key of the backup custodian)}"

if ! command -v vault >/dev/null 2>&1; then
  echo "SKIPPED: vault CLI not installed; no snapshot taken." >&2
  exit 0
fi
if ! command -v age >/dev/null 2>&1; then
  echo "ERROR: age is not installed; refusing to write an unencrypted snapshot." >&2
  exit 1
fi

umask 077
mkdir -p "$SNAPSHOT_DIR"

stamp="$(date -u +%Y%m%dT%H%M%SZ)"
raw="${SNAPSHOT_DIR}/raft-${stamp}.snap"
enc="${raw}.age"
partial="${enc}.partial"

cleanup() {
  # The plaintext snapshot must never survive this script.
  rm -f "$raw" "$partial"
}
trap cleanup EXIT

# 1. Stream a consistent snapshot from the active node (standbys redirect the CLI).
VAULT_CLIENT_TIMEOUT="${VAULT_CLIENT_TIMEOUT:-10m}" \
  vault operator raft snapshot save "$raw"

# 2. Validate the archive before encrypting it: inspect fails on empty or truncated files.
if ! vault operator raft snapshot inspect "$raw" >/dev/null; then
  echo "ERROR: snapshot failed inspection; no archive was kept." >&2
  exit 1
fi

# 3. Encrypt at rest. The .snap file contains every token and secret (encrypted by the
#    barrier); it is only ever stored encrypted with a key the Vault operators do not hold.
age -r "$AGE_RECIPIENT" -o "$partial" "$raw"
mv -f "$partial" "$enc"

# 4. Prune local archives older than KEEP_DAYS. Offsite shipping of "$SNAPSHOT_DIR" is the
#    backup system's job; this script only manages the local staging copy.
find "$SNAPSHOT_DIR" -maxdepth 1 -type f -name 'raft-*.snap.age' \
  -mtime +"${KEEP_DAYS:-14}" -print -delete

echo "snapshot written: $enc ($(wc -c <"$enc") bytes)"
