# ---------------------------------------------------------------------------
# Vault Agent — standalone configuration.
# AppRole auto-auth, file sink, local cache and template rendering.
# Install path on the host: /etc/vault/agent.hcl (see config/vault-agent.service).
#
# <ANGLE_BRACKETS> are placeholders; every field name is a real Vault Agent field.
# Minimum Vault version: 1.15+ (template_config.static_secret_render_interval
# itself needs 1.8+).
#
# Do NOT export VAULT_ADDR on the agent host unless it points at the real Vault
# server: the environment overrides `vault.address` below, and pointing it at the
# agent's own listener (127.0.0.1:8200) creates a request loop.
# Precedence: config file < environment variables < CLI flags.
# ---------------------------------------------------------------------------

# pid_file: optional; lets systemd or an operator find the running agent process.
pid_file = "/run/vault-agent/agent.pid"

# exit_after_auth = false keeps the agent running after the first login so the cache,
# token renewal and template re-rendering stay active. Set it to true for a one-shot
# run (an init container or a Type=oneshot unit): the agent authenticates, writes its
# sinks and renders its templates, then exits 0. Default is false.
exit_after_auth = false

# vault: how the agent reaches the Vault server. TLS verification stays on; set
# ca_cert to your private CA when Vault uses an internal certificate.
vault {
  address = "https://<VAULT_ADDR>"

  # retry: exponential backoff while Vault is unreachable.
  # Default num_retries is 12; -1 disables retries, 0 retries forever.
  retry {
    num_retries = 5
  }
}

# auto_auth: log in once with the AppRole role_id + secret_id, then renew the token
# before its TTL expires. If renewal is denied, the agent logs in again with
# exponential backoff (min_backoff 1s, max_backoff 5m by default).
auto_auth {
  method "approle" {
    # mount_path defaults to auth/<type>; write it out so a moved mount is obvious.
    mount_path = "auth/approle"

    config = {
      # Required: the role_id delivered by your provisioning tooling.
      role_id_file_path = "/etc/vault/role-id"

      # Optional: the secret_id. Omit it only if the role sets bind_secret_id = false.
      secret_id_file_path = "/etc/vault/secret-id"

      # Default is true (the file is deleted after the first read). Keep it false when
      # your delivery tool re-writes the file on every start; with true, a restarted
      # agent needs a freshly written secret-id file to log in again.
      remove_secret_id_file_after_reading = false
    }
  }

  # sink "file": the auto-auth token is written here whenever it is issued or changes,
  # so other local processes can read it. Keep the parent directory mode 0700 and treat
  # the file as a credential (rotate-revoke.md shows how to revoke it).
  sink "file" {
    config = {
      path = "/tmp/vault-agent-token"
    }
  }
  # Advanced sink options, not needed here: wrap_ttl to response-wrap the token before
  # writing it, or dh_type = "curve25519" plus dh_path to encrypt it to the sink's
  # public key so the clear token never touches the file.
}

# cache: in-memory cache of tokens and leases created THROUGH the agent. Templates
# read through it and the listener below serves it to local clients, so one login
# serves many renders and requests. `use_auto_auth_token = true` makes the listener
# attach the auto-auth token to requests that arrive without one.
#
# The equivalent option in the newer proxy stanza is:
#   api_proxy { use_auto_auth_token = true }
# Use one or the other, never both: cache.use_auto_auth_token, cache.enforce_consistency
# and cache.when_inconsistent exist for backwards compatibility and cannot be combined
# with api_proxy settings. When a cache block is present, at least one template or
# listener must also be present.
cache {
  use_auto_auth_token = true
}

# listener: loopback-only endpoint backed by the cache. tls_disable = true is acceptable
# here ONLY because the socket never leaves 127.0.0.1; remote clients must use TLS.
listener "tcp" {
  address     = "127.0.0.1:8200"
  tls_disable = true
}

# template_config: agent-wide renderer behaviour (at most one block).
template_config {
  # Non-leased KV v2 secrets are re-fetched on this interval (default 5m, Vault 1.8+).
  static_secret_render_interval = "5m"

  # Exit non-zero instead of retrying forever when a template cannot be rendered.
  # Pairs well with systemd Restart=on-failure and with one-shot jobs.
  exit_on_retry_failure = true
}

# template: render one file per destination. perms = "0600" keeps rendered credentials
# owner-only; backup = true (the default) keeps the previous render as <dest>.bak so a
# failed render never leaves an empty file behind. error_on_missing_key makes a typo in
# a template fail loudly instead of silently writing an empty value.
template {
  source               = "/etc/vault/templates/app-config.ctmpl"
  destination          = "/etc/app/config.json"
  perms                = "0600"
  error_on_missing_key = true
}

# Optional second template for dynamic database credentials. Enable it only when the
# database secrets engine, its connection and the role `app` exist (see
# ../../secrets/database/README.md). The agent re-fetches the lease at about 90% of its
# TTL (template_config.lease_renewal_threshold, default 0.9).
# template {
#   source               = "/etc/vault/templates/db-creds.ctmpl"
#   destination          = "/etc/app/db-creds.json"
#   perms                = "0600"
#   error_on_missing_key = true
# }
