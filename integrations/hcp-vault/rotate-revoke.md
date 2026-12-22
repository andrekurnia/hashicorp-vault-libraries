# Rotate, revoke and tear down — HCP Vault Dedicated

This page covers the lifecycle of everything the walkthrough creates on an HCP Vault Dedicated cluster: the admin token, the application secret, short-lived application tokens, leases, the policy and secrets engine, network exposure, and finally the cluster itself. All commands target the top-level `admin` scope — **set the `VAULT_NAMESPACE` environment variable to `admin` in your shell** before running them, and export the connection settings once:

```bash
export VAULT_ADDR="https://<HCP_VAULT_CLUSTER>.public.hashicorp.cloud:8200"
export VAULT_TOKEN="<ADMIN_TOKEN>"
# (set VAULT_NAMESPACE to admin in this shell)
```

Commands that change or destroy state are marked **destructive**. Nothing here prints secret values.

## 1. Rotate the admin token

The admin token is issued by the HCP portal with the `hcp-root` policy and a fixed **6-hour** TTL. There is no long-lived admin credential and no renew command: rotation means letting the old one expire and generating a new one when you need it.

1. In the HCP portal open **Vault clusters** → your cluster → **Quick actions** → **Generate token** → **Copy**.
2. Store the new value as `<ADMIN_TOKEN>` in your password manager and shell. The previous token keeps working until its own 6-hour TTL runs out; if you generated it early, simply stop using it.
3. Do **not** edit the `hcp-root` policy to extend access. HCP resets it to its default definition and manual recovery can delay support.
4. Reduce the need for an admin token at all: enable a real auth method (AppRole, JWT/OIDC, Kubernetes — see [../cicd/README.md](../cicd/README.md) and [../../auth/jwt/README.md](../../auth/jwt/README.md)) with role-level `token_ttl` and `token_max_ttl`, and give applications a policy such as `policies/app-read-config.hcl`.

Verify the current token metadata (never prints the token):

```bash
vault token lookup
# Expect policies ["hcp-root"], ttl / expire_time counting down from 6h
```

## 2. Rotate the application secret

KV v2 keeps versions, so rotation is a new write to the same path:

```bash
vault kv put secret/app/config username="<DB_USERNAME>" password="<DB_PASSWORD>"
vault kv metadata get secret/app/config
```

- Each `vault kv put` creates a new version (`current_version` increments). Applications reading `secret/data/app/config` get the latest version.
- Soft-delete the latest version (recoverable): `vault kv delete secret/app/config`.
- Restore a soft-deleted version: `vault kv undelete -versions=<VERSION> secret/app/config`.
- **Destructive** — remove all versions and metadata: `vault kv metadata delete secret/app/config`. Version numbers are not reused after this.

## 3. Revoke application tokens

```bash
# Revoke the 15-minute token created in the walkthrough by its accessor (preferred: no token value needed)
vault token revoke -accessor <APP_TOKEN_ACCESSOR>

# Or revoke by token value if you still hold it (for example after a leak)
vault token revoke "<APP_TOKEN>"

# List token accessors to find tokens you issued (metadata only)
vault list auth/token/accessors
```

- Tokens minted with `-ttl=15m` expire on their own; revoking by accessor makes the window shorter.
- To revoke every token issued by a dedicated auth method mount you added, use `vault token revoke -mode path auth/<mount>` (for example `auth/approle`). Tokens issued by other mounts, including the admin token, are not affected.

## 4. Revoke leases

KV v2 creates no leases. If you add a dynamic secrets engine (database, AWS, PKI), revoke its leases explicitly:

```bash
vault lease revoke -prefix database/creds/app-readonly
vault lease revoke -prefix aws/creds/ci-deploy
```

Adjust the prefixes to the roles you created. Revoking a lease revokes the dynamically generated credential behind it.

## 5. Remove policies, auth methods and secrets engines

```bash
# Remove the application policy
vault policy delete app-read-config

# Disable an auth method you enabled for this deployment (destructive: revokes its tokens)
vault auth disable <AUTH_MOUNT_PATH>

# Destructive: disable the KV mount, deleting all its secrets and versions
vault secrets disable secret/
```

If `secret/` was pre-created by the cluster template, prefer leaving it in place and deleting only the data you wrote (`vault kv metadata delete secret/app/config`).

## 6. Restrict or remove network access

- **Switch to private only:** HCP portal → cluster → **Cluster networking** → **Edit** → **Cluster accessibility** → **Private**. Public URLs stop answering; use the **Private** URL through private connectivity. The portal's "Launch web UI" still works.
- **Tighten the IP allow list:** on the same **Cluster networking** screen set **Allow select IPs only** to just your operator and runner egress ranges in CIDR notation; remove ranges that are no longer needed.
- **Confirm audit streaming target:** ensure audit logs still flow to your SIEM (portal or Terraform `audit_log_config`) before and after any network change.

## 7. Delete the cluster

**Destructive and irreversible** — all secrets, policies, tokens, leases and audit history inside the cluster are lost.

- **HCP portal:** **Vault clusters** → select the cluster → delete it from the cluster's management actions. You may be asked to type the cluster name to confirm.
- **Terraform:** if the cluster was created with `config/hcp-vault.tf`, remove the `lifecycle { prevent_destroy = true }` block first, then run `terraform destroy` from your own working copy. Destroying the cluster does not delete the HVN unless you also remove `hcp_hvn.vault_hvn`.

## 8. Verify removal

```bash
vault secrets list            # secret/ absent if you disabled it
vault policy list             # app-read-config absent
vault token lookup -accessor <APP_TOKEN_ACCESSOR>
# Expect: Code 403 / token not found after revocation
```

For the cluster itself, the HCP portal lists only the clusters that still exist; a deleted cluster disappears from **Vault clusters** and its endpoint URL stops resolving.

## 9. Emergency checklist

| Situation | Immediate steps |
| --- | --- |
| Admin token leaked | Generate a new admin token in the HCP portal and stop using the old one (it expires within 6 hours of issue; if the leak happened shortly after generation, contact HashiCorp support and restrict network access meanwhile). Review the streamed audit logs for unexpected calls. |
| Application token leaked | `vault token revoke -accessor <ACCESSOR>` immediately; the policy is read-only on one path, then rotate the secret with a new `vault kv put` version. |
| Secret value leaked | Write a new version with `vault kv put secret/app/config ...`, update consumers, and soft-delete or destroy the old version. |
| Cluster reachable from unexpected networks | HCP portal → **Cluster networking** → **Allow select IPs only** with your ranges, or switch to **Private**. |
| Audit logs stopped arriving | Re-check the streaming target configuration in the HCP portal or Terraform `audit_log_config`, including the target's own credentials. |
| Cluster unhealthy, sealed or upgraded unexpectedly | Open a HashiCorp support ticket from the HCP portal; server diagnostic logs are not exposed to customers. |
