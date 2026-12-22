# Rotation and revocation — Consul storage integration

This page covers rotating the credentials and keys involved in running Vault on Consul storage, revoking Vault tokens and leases, and removing the resources created by the example. Commands are for a real cluster unless marked **lab**; the lab uses placeholder values only.

Conventions used below:

- `<OLD_TOKEN_ACCESSOR>` / `<NEW_TOKEN_ACCESSOR>` — AccessorID values printed by `consul acl token create` / `consul acl token list`.
- `<APP_TOKEN_ACCESSOR>` — accessor of a Vault application token minted with `vault token create`.
- `<CONSUL_ACL_TOKEN>` — the Consul SecretID Vault uses (never commit it).
- Run Consul commands with an administrative `CONSUL_HTTP_TOKEN`; run Vault commands with `VAULT_ADDR` and an administrative `VAULT_TOKEN` exported.

## 1. Rotate the Consul ACL token used by Vault

Do this on a schedule and immediately if the token may have leaked. Create the replacement first, roll it out, then delete the old one.

```bash
# 1. Confirm the policy is still the least-privilege version from this repo.
consul acl policy read -name vault-storage

# 2. Create a second token bound to the same policy.
consul acl token create -policy-name vault-storage \
  -description "Vault storage backend (rotated)"
# Note the new SecretID (use it as <CONSUL_ACL_TOKEN>) and its AccessorID.

# 3. Roll it out to every Vault node, one node at a time:
#    - Preferred: update CONSUL_HTTP_TOKEN in the Vault service environment
#      and restart the Vault process.
#    - Otherwise: update the `token` field in config/vault-consul.hcl and restart.
#    Wait until `vault status` is healthy on the restarted node before moving on.

# 4. After every node uses the new token, delete the old one.
consul acl token list
consul acl token delete -id <OLD_TOKEN_ACCESSOR>

# 5. Verify Vault still works and the old token is gone.
vault status
consul acl token read -id <OLD_TOKEN_ACCESSOR>   # expect: not found
bash verify.sh
```

If you rotated the policy rules themselves (for example you narrowed `path`), update it in place with the same command used to create it, then restart Vault nodes one at a time:

```bash
consul acl policy create -name vault-storage -rules @config/consul-vault-policy.hcl
```

## 2. Rotate TLS certificates

- **Vault listener certificate** (`tls_cert_file`, `tls_key_file` in `config/vault-consul.hcl`): issue the replacement certificate from your PKI, install it on each node, and restart Vault nodes one at a time. Confirm with `vault status` against `https://<VAULT_NODE_IP>:8200` and check the served certificate with your usual tooling. Revoke the old certificate in your PKI if it was compromised.
- **Consul client certificate** (`tls_cert_file`, `tls_key_file`, `tls_ca_file` in the `storage "consul"` stanza): install the replacement, restart Vault nodes one at a time, and confirm Vault remains unsealed and `consul catalog services` still lists `vault`.
- **Consul CA certificate** (`tls_ca_file`): during a CA rotation, distribute the new trust bundle first, then roll the leaf certificates, then remove the old CA from the bundle.

## 3. Revoke Vault tokens

```bash
# Revoke one application token by its accessor (does not require the token value).
vault token revoke -accessor <APP_TOKEN_ACCESSOR>

# List accessors to find tokens created for this example (accessors are not
# token values and are safe to display).
vault list auth/token/accessors

# Revoke any other accessor you collected for this example, one at a time.
vault token revoke -accessor <OTHER_TOKEN_ACCESSOR>
```

Revoking a token immediately invalidates it and any child tokens it created. If you have a dedicated auth mount for applications (for example a JWT or AppRole mount), you can instead revoke everything issued through that mount in one step with `vault token revoke -mode path auth/<mount>` (for example `auth/approle`), then remove the mount itself as shown in section 5.

If you want to stop new tokens from being issued with the application policy, delete the policy as shown in section 5; existing tokens keep their embedded policy until revoked or expired. Tokens minted with `-ttl=15m` in the example expire on their own within 15 minutes.

## 4. Revoke leases

KV v2 secrets do not create leases, so the example's `secret/app/config` value needs no lease revocation. If you also run dynamic secrets engines on the same Vault server, revoke their leases by prefix:

```bash
vault lease revoke -prefix database/creds/app-readonly
vault lease revoke -prefix aws/creds/ci-deploy
```

Replace the prefixes with the mounts actually enabled on your server (`vault secrets list`). `vault lease revoke -prefix` revokes every lease under the prefix and deletes the dynamic credentials at the target system where the engine supports it.

## 5. Remove and disable resources

```bash
# Remove the application Vault policy (existing tokens keep it until revoked/expired).
vault policy delete app-read-config

# Destroy the KV v2 data and metadata at the example path (destructive, irreversible).
vault kv metadata delete secret/app/config

# Disable the KV mount entirely (destructive: removes all data under secret/).
vault secrets disable secret/

# Lab only: stop Vault (Ctrl-C in terminal 2) and the Consul dev agent (Ctrl-C in terminal 1).
```

Removing the Consul side of a real deployment (only after Vault is decommissioned or moved off Consul storage):

```bash
# Delete the token Vault used; Vault loses storage access, so stop Vault first.
consul acl token delete -id <OLD_TOKEN_ACCESSOR>

# Delete the Consul ACL policy once no token references it.
consul acl policy delete -name vault-storage
```

> Deleting the Consul ACL token while Vault is still running on Consul storage causes Vault to lose access to its data. It will seal or fail requests. To recover, create a new token bound to `vault-storage`, export it as `CONSUL_HTTP_TOKEN`, and restart Vault. Never delete keys under `vault/` in Consul while Vault still depends on them.

## 6. Verify removal

```bash
vault secrets list          # secret/ no longer listed after `vault secrets disable secret/`
vault policy list           # app-read-config no longer listed after `vault policy delete`
vault token lookup -accessor <APP_TOKEN_ACCESSOR>   # expect: token not found
consul acl token list       # old storage token no longer listed
consul acl policy list      # vault-storage no longer listed once deleted
consul catalog services     # no `vault` entry once all Vault nodes are stopped
consul kv get -keys vault/  # only meaningful while Vault still uses Consul storage
```

## 7. Emergency checklist

| Situation | Immediate action |
| --- | --- |
| Consul ACL token leaked | Create a new token, roll it to all Vault nodes, delete the old token (section 1). Review Consul audit/agent logs for writes outside normal Vault activity. |
| Application Vault token leaked | `vault token revoke -accessor <APP_TOKEN_ACCESSOR>` — the policy could only read one KV path and the token expires within 15 minutes anyway. |
| Root token leaked | Revoke it (`vault token revoke "<ROOT_TOKEN>"`), generate a new one per your root-token procedure, and audit `vault audit` device logs. |
| Consul storage data lost or corrupted | Restore the `vault/` prefix from a Consul snapshot taken alongside a Vault snapshot; test restores regularly. Vault cannot reconstruct data that Consul no longer holds. |
| Decommissioning the lab | Ctrl-C in terminals 1 and 2. Dev agents are in-memory, so no state persists. |
