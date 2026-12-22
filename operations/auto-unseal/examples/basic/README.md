# auto-unseal — basic walkthrough (initialize and restart an auto-unsealed node)

This walkthrough configures a **fresh Vault OSS node** with cloud KMS auto-unseal (AWS KMS is
shown; Azure Key Vault and GCP Cloud KMS use the same commands with their own config file),
initializes it with recovery keys instead of unseal keys, proves that a restart needs no operator
unseal, and issues least-privilege monitoring and break-glass tokens.

**Prerequisite infrastructure, not a dev server.** Auto-unseal needs a real node that can reach
a cloud KMS, so this walkthrough cannot run against `vault server -dev` (which is in-memory,
always unsealed and local development only). This repository makes no cloud API calls: the KMS
key and the node's cloud identity must already exist, created by your platform team. Commands
that provision cloud resources are deliberately not included.

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`), and a terminal with network access to the node
  and to the cloud KMS endpoint.
- A **fresh single-node Vault OSS** installation (systemd unit from
  [`../../../raft-ha/config/vault.service`](../../../raft-ha/config/vault.service)) with TLS
  certificates in `/etc/vault/tls/`.
- A cloud KMS key and a cloud identity for the node:
  - **AWS KMS:** key ID/ARN plus an instance profile with `kms:Encrypt`, `kms:Decrypt`,
    `kms:DescribeKey` on that key ([`../../config/aws-iam-policy.json`](../../config/aws-iam-policy.json)).
  - **Azure Key Vault:** vault name, key name, tenant ID and a managed identity that may wrap and
    unwrap with the key.
  - **GCP Cloud KMS:** project, key ring and crypto key, plus a service account with
    `cloudkms.cryptoKeyVersions.useToEncrypt`, `cloudkms.cryptoKeyVersions.useToDecrypt` and
    `cloudkms.cryptoKeys.get`.
- Five people who will each hold one recovery key share offline (threshold three).
- No existing `VAULT_ADDR` or `VAULT_TOKEN` in your shell:

  ```bash
  unset VAULT_ADDR VAULT_TOKEN
  ```

## Step 1 — install the seal configuration on the node

```bash
# AWS KMS example. For Azure use ../../config/vault-azurekeyvault.hcl,
# for GCP use ../../config/vault-gcpckms.hcl — the steps below are identical.
sudo install -m 0600 ../../config/vault-awskms.hcl /etc/vault.d/vault.hcl

# Replace every <PLACEHOLDER> in /etc/vault.d/vault.hcl (KMS key, region, node_id,
# hostname and TLS paths). Then start the node:
sudo systemctl start vault
```

```bash
export VAULT_ADDR="https://<NODE_HOSTNAME>:8200"
vault status                    # Initialized: false, Sealed: true, Seal Type: awskms
```

## Step 2 — initialize with recovery keys (no unseal keys are produced)

```bash
vault operator init -recovery-shares=5 -recovery-threshold=3
```

The output lists `Recovery Key 1` … `Recovery Key 5` and the `Initial Root Token`. There is **no**
`Unseal Key` line. Give each recovery key to a different custodian and keep it offline; any three
can authorize generating a new root token, rekeying the recovery key or migrating the seal.

The node unseals itself through KMS right after initialization. Do not run
`vault operator unseal` — there is nothing for a key holder to submit:

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status                    # Sealed: false, Seal Type: awskms
vault read -format=json sys/seal-status | grep -E '"(initialized|sealed|type|migration)"' || true
```

## Step 3 — prove that a restart is hands-free

```bash
sudo systemctl restart vault
# Give the process a few seconds to reach KMS; then, without any unseal command:
vault status                    # Sealed: false, Seal Type: awskms
```

If the node stayed sealed, its log shows why the KMS call failed:

```bash
sudo journalctl -u vault -n 50 --no-pager
```

## Step 4 — create least-privilege tokens

```bash
vault policy write seal-status-reader ../../policies/seal-status-reader.hcl
vault policy write seal-operator      ../../policies/seal-operator.hcl

# Monitoring token: 1 hour TTL, hard cap of 24 hours; read-only on seal status, health, leader.
vault token create \
  -policy=seal-status-reader \
  -ttl=1h -max-ttl=24h \
  -display-name=seal-monitor \
  -field=token > /tmp/seal-monitor-token

# Break-glass token: 15 minutes, hard cap of 1 hour. Store it in the break-glass vault.
vault token create \
  -policy=seal-operator \
  -ttl=15m -max-ttl=1h \
  -display-name=seal-breakglass \
  -field=token > /tmp/seal-breakglass-token

export VAULT_TOKEN="$(cat /tmp/seal-monitor-token)"
vault read sys/leader                       # ha_enabled, is_self, leader addresses (no secrets)
vault token capabilities sys/seal-status    # [read]
vault token capabilities sys/seal           # [deny] — sealing needs the break-glass token
vault token capabilities sys/unseal         # [deny] — unsealing is authorized by KMS, not tokens
vault token capabilities sys/rekey-recovery-key/init   # [deny]
vault token lookup                          # ttl counts down from 1h, policies=[seal-status-reader]
```

## Step 5 — retire the bootstrap root token

```bash
export VAULT_TOKEN="<ROOT_TOKEN>"
vault token revoke "<ROOT_TOKEN>"
vault token lookup "<ROOT_TOKEN>"           # Code: 403, permission denied (expected)
```

From now on, a new root token is created through the quorum-controlled
`vault operator generate-root` flow, authorized by three of the five recovery keys — see
[`../../../rekey/rotate-revoke.md`](../../../rekey/rotate-revoke.md).

## Step 6 — verify

Run the read-only checks from [`../../verify.sh`](../../verify.sh) with the monitoring token:

```bash
export VAULT_TOKEN="$(cat /tmp/seal-monitor-token)"
bash ../../verify.sh
```

Expected: `[OK] node is unsealed with auto-unseal seal type: awskms`, seal-status showing
`"sealed": false` and `"type": "awskms"`, and capability probes showing `[read]` on
`sys/seal-status` and `[deny]` on `sys/seal`.

## Step 7 — rotate / revoke / tear down

Cloud key rotation, recovery-key rekeying, token revocation, seal migration back to Shamir and
removal of the example policies are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For the
ephemeral tokens created here:

```bash
export VAULT_ADDR="https://<NODE_HOSTNAME>:8200"

# Revoke the monitoring token with its own value (issued in step 4).
export VAULT_TOKEN="$(cat /tmp/seal-monitor-token)"
vault token revoke -self

# Revoke the break-glass token with its own value.
export VAULT_TOKEN="$(cat /tmp/seal-breakglass-token)"
vault token revoke -self

unset VAULT_ADDR VAULT_TOKEN
rm -f /tmp/seal-monitor-token /tmp/seal-breakglass-token
```

An operator token that holds `sudo` on `auth/token/accessors` can list token accessors, and one
with `update` on `auth/token/revoke-accessor` can revoke any token by accessor instead
(`vault token revoke -accessor "<ACCESSOR>"`), as listed in
[`../../rotate-revoke.md`](../../rotate-revoke.md).

Destroying the cloud KMS key is **not** a teardown step for a cluster you still need: a
permanently deleted key makes the data unrecoverable.

## What just happened

- **Recovery keys replaced unseal keys.** Initialization returned five recovery keys instead of
  unseal keys because the root key is wrapped by KMS, not by Shamir shares. Any three recovery
  keys authorize root-token generation; none of them can decrypt the root key.
- **Unsealing is an identity, not a secret.** The node unsealed because its attached cloud
  identity was allowed to decrypt with the KMS key. That is why the blast radius of the node's
  IAM role, managed identity or service account is the same as an unseal quorum — keep it narrow.
- **Restarts need no humans.** The restart in step 3 came back unsealed with no
  `vault operator unseal`, which is the operational point of auto-unseal.
- **Least privilege.** The monitoring token can read seal status, health and leader only
  (`[deny]` everywhere else). Sealing is deliberately reserved for a 15-minute break-glass
  token, because an API seal on an auto-unseal node keeps it sealed until the process restarts.
