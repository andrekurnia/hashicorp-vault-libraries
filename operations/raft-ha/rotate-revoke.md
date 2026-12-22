# raft-ha — rotate, revoke and tear down

Every command below is destructive or state-changing. Run them deliberately with the right
token: an operator token holding [`policies/raft-operator.hcl`](policies/raft-operator.hcl) for
cluster changes, and the root token (or a policy that grants `sudo` on the exact path) only
where noted. For the throwaway local lab from [`examples/basic/README.md`](examples/basic/README.md)
the initial root token printed by `vault operator init` is fine.

```bash
export VAULT_ADDR="https://<NODE_1_HOSTNAME>:8200"
export VAULT_TOKEN="<OPERATOR_OR_ROOT_TOKEN>"
```

## 1. Rotate keys and certificates

### Node TLS certificates (rolling, no downtime)

Vault reloads listener certificates on `SIGHUP`. Replace one node at a time and confirm the new
expiry before continuing:

```bash
# On vault-1: install the renewed certificate and key, then reload the process (SIGHUP).
sudo install -m 0644 vault.crt /etc/vault/tls/vault.crt
sudo install -m 0600 vault.key /etc/vault/tls/vault.key
sudo systemctl reload vault                 # sends SIGHUP via ExecReload

# Confirm the certificate the node now serves before touching vault-2.
echo | openssl s_client -connect vault-1.example.com:8200 -servername vault-1.example.com 2>/dev/null \
  | openssl x509 -noout -subject -enddate
```

Repeat for every node, one at a time. Confirm the cluster is healthy again with
`bash verify.sh` after each node.

### Unseal keys (Shamir shares) and the storage encryption key

Both are covered in detail in [`operations/rekey/rotate-revoke.md`](../rekey/rotate-revoke.md):

```bash
# Re-split the unseal keys for the barrier. Runs on the ACTIVE node; requires a quorum of
# current unseal keys. Auto-unseal clusters use `-target=recovery` to re-split recovery keys.
vault operator rekey -init -key-shares=5 -key-threshold=3

# Rotate the storage encryption key (encrypts new values with a fresh key term).
# Root-protected: requires update plus sudo on sys/rotate.
vault operator rotate
vault operator key-status                    # shows Key Term, Install Time, Encryption Count
```

### Root token and operator tokens

```bash
# Create a replacement root token through the quorum-controlled generate-root flow,
# then revoke the old one.
vault token revoke "<OLD_ROOT_TOKEN>"

# Operator tokens are short-lived (30m TTL). Revoke by value or by accessor:
vault token revoke "<OPERATOR_TOKEN>"
vault list -format=json auth/token/accessors | jq -r '.[]'   # listing accessors needs sudo
vault token revoke -accessor "<ACCESSOR>"
```

## 2. Remove a node from the cluster

```bash
# 1. Read the server_id of the peer you are retiring.
vault operator raft list-peers

# 2. Remove it (update on sys/storage/raft/remove-peer).
vault operator raft remove-peer <SERVER_ID>

# 3. On the removed node: stop Vault and delete its Raft data so it can never rejoin
#    with stale state or serve old data if it is ever started again.
sudo systemctl stop vault
sudo rm -rf /vault/data/*

# 4. Confirm the remaining peers still form a quorum.
vault operator raft list-peers
vault read sys/health
```

For a planned failover before maintenance, hand leadership to a healthy standby first:

```bash
vault operator step-down                     # update + sudo on sys/step-down
```

## 3. Revoke leases

Revoking a token revokes the leases in its tree. If you are decommissioning a client or
application, revoke the dynamic credentials it still holds:

```bash
vault lease lookup "<LEASE_ID>"
vault lease renew -increment=30m "<LEASE_ID>"       # only if the credential is still needed
vault lease revoke "<LEASE_ID>"
vault lease revoke -prefix database/creds/app-readonly   # every lease under one role prefix
```

## 4. Remove the example policies

```bash
vault policy delete raft-operator
vault policy delete health-reader
vault policy list
```

## 5. Tear down the local lab

Stop each of the three `vault server -config=...` processes with `Ctrl+C`, then remove the lab
data and temporary files. Because the lab uses on-disk Raft data under `/tmp/vault-lab`, the
unseal keys only make sense for as long as that directory exists:

```bash
unset VAULT_ADDR VAULT_TOKEN
rm -rf /tmp/vault-lab /tmp/raft-ops-token
```

In production, wiping a node is a separate decision per node: remove the peer first (section 2),
stop Vault, then destroy the data directory and any local seal material before the hardware is
re-imaged or reused.

## 6. Verify the removals

```bash
vault operator raft list-peers               # removed peer is gone; remaining peers are voters
vault operator members                       # active node plus the peers it has heard from
vault policy list                            # raft-operator / health-reader removed
vault token lookup "<OPERATOR_TOKEN>"        # "Code: 403" / "permission denied" after revocation
bash verify.sh                               # read-only cluster checks still pass for the operator
```
