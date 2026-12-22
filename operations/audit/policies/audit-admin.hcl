# Audit administrator policy: list, enable and disable audit devices, and compute audit hashes.
# Intended for a short-lived operator token (-ttl=30m -max-ttl=2h) used while changing audit
# configuration, never for applications or monitoring. Enabling and disabling audit devices
# happens on root-protected endpoints, so Vault requires sudo in addition to the listed
# capabilities; those are the only two path blocks here that carry sudo.

# List enabled audit devices and their options (`vault audit list`, with or without -detailed).
# Vault requires sudo on sys/audit in addition to read because it is root-protected.
path "sys/audit" {
  capabilities = ["read", "sudo"]
}

# Enable, inspect, update and disable a specific audit device (`vault audit enable`,
# `vault audit disable file/`).
# Vault requires sudo on sys/audit/* because these endpoints are root-protected.
path "sys/audit/*" {
  capabilities = ["create", "read", "update", "delete", "sudo"]
}

# Ask an enabled audit device for the HMAC of a known string
# (`vault write sys/audit-hash/file input="<STRING>"`), so log entries can be matched without
# reversing the hash. Read-only in effect and not root-protected, so it needs update only.
path "sys/audit-hash/*" {
  capabilities = ["update"]
}
