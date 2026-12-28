# snapshot-restore — basic walkthrough (save, inspect, restore into a fresh node)

This walkthrough runs **two throwaway single-node Raft Vault processes on 127.0.0.1**: a
"source" cluster on port 8200 and a fresh, isolated "restore target" on port 8300. You initialize
the source, write a placeholder secret, take and inspect a snapshot, delete the secret, then
restore the snapshot into the freshly initialized target and confirm the data came back.

**Local lab only.** Loopback addresses, TLS disabled, data under `/tmp/vault-snap-lab`; local
development only, never for real secrets or production. It uses Raft (not `vault server -dev`,
which is in-memory) because snapshots require integrated storage. The production procedure is in
[`../../README.md`](../../README.md); the isolated-target template is
[`../../config/restore-node.hcl`](../../config/restore-node.hcl).

## Prerequisites

- `vault` CLI 1.15+ on `PATH` (`vault version`), `curl`, and three terminals.
- Free local ports `8200/8201` (source) and `8300/8301` (target).
- `age` is optional here (the lab snapshot stays in `/tmp`); the production script in
  [`../../config/raft-snapshot.sh`](../../config/raft-snapshot.sh) requires it.
- A clean shell and no old lab data:

  ```bash
  unset VAULT_ADDR VAULT_TOKEN
  rm -rf /tmp/vault-snap-lab
  mkdir -p /tmp/vault-snap-lab
  ```

- Run commands from this directory (`operations/snapshot-restore/examples/basic/`) so the
  relative paths to `../../config/` and `../../policies/` resolve.

## Step 1 — start the source cluster (terminal 1)

```bash
vault server -config=../../config/local-lab/source.hcl
```

## Step 2 — initialize the source and give it some state (terminal 2)

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
vault operator init -key-shares=5 -key-threshold=3
```

Record the five `Unseal Key` values and the `Initial Root Token` out-of-band (a password
manager). They are the **original** cluster keys you need again after the restore. Then:

```bash
export VAULT_TOKEN="<SOURCE_ROOT_TOKEN>"
vault operator unseal "<UNSEAL_KEY_1>"
vault operator unseal "<UNSEAL_KEY_2>"
vault operator unseal "<UNSEAL_KEY_3>"
vault status                                    # Sealed: false, HA Mode: active

# Mount a KV v2 engine with explicit lease TTLs (a convention for every mount in this repo)
# and write one placeholder value — never real credentials in documentation or shell history.
vault secrets enable -path=secret -version=2 \
  -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/snap-demo/note text="changeme"
vault kv metadata get secret/snap-demo/note     # version 1 exists
```

## Step 3 — create the snapshot operator token and save a snapshot

```bash
vault policy write snapshot-operator ../../policies/snapshot-operator.hcl

# Short-lived token: 30 minute TTL, hard cap of 2 hours. It is saved BEFORE the snapshot,
# so this token exists inside the snapshot and is valid again on the restored cluster.
vault token create \
  -policy=snapshot-operator \
  -ttl=30m -max-ttl=2h \
  -display-name=snapshot-ops \
  -field=token > /tmp/snap-ops-token

export VAULT_TOKEN="$(cat /tmp/snap-ops-token)"
vault token capabilities sys/storage/raft/snapshot          # [read]
vault token capabilities sys/storage/raft/snapshot-force    # [update]
vault token capabilities sys/policy                         # [deny]

VAULT_CLIENT_TIMEOUT=10m \
  vault operator raft snapshot save /tmp/vault-snap-lab/source.snap
ls -lh /tmp/vault-snap-lab/source.snap
vault operator raft snapshot inspect /tmp/vault-snap-lab/source.snap
```

`inspect` prints a table with the key count and space used — proof the archive is complete.
Now change the source so the restore has something to prove: delete the secret.

```bash
export VAULT_TOKEN="<SOURCE_ROOT_TOKEN>"
vault kv delete secret/snap-demo/note
vault kv metadata get -format=json secret/snap-demo/note | grep -E '"(current_version|deletion_time)"' || true
```

Stop the source process with `Ctrl+C` in terminal 1. The snapshot file is all you need from here.

## Step 4 — start and freshly initialize the restore target (terminal 3)

```bash
vault server -config=../../config/local-lab/target.hcl
```

In terminal 2, initialize the target with its own **temporary** keys and root token. This
bootstrap exists only so Vault accepts the restore; the restore replaces it:

```bash
export VAULT_ADDR="http://127.0.0.1:8300"
vault operator init -key-shares=5 -key-threshold=3
# Record these TEMPORARY target keys and root token for this step only.

export VAULT_TOKEN="<TEMP_ROOT_TOKEN>"
vault operator unseal "<TEMP_UNSEAL_KEY_1>"
vault operator unseal "<TEMP_UNSEAL_KEY_2>"
vault operator unseal "<TEMP_UNSEAL_KEY_3>"
vault status                                     # empty, unsealed target
vault secrets list                               # no secret/ mount yet
```

## Step 5 — force-restore the snapshot into the target

```bash
export VAULT_TOKEN="<TEMP_ROOT_TOKEN>"
VAULT_CLIENT_TIMEOUT=10m \
  vault operator raft snapshot restore -force /tmp/vault-snap-lab/source.snap
```

`-force` is required because the target was initialized with new keys that do not match the
snapshot (this is the documented restore procedure for a freshly initialized target). The command
returns as soon as the snapshot is accepted; the swap runs in the background and the target seals
itself with the **source** cluster's barrier. Watch terminal 3 for the restore messages, then
unseal the target with the **original source unseal keys**:

```bash
vault status                                     # Sealed: true, Unseal Progress: 0/3
vault operator unseal "<UNSEAL_KEY_1>"           # original source share 1 of 3
vault operator unseal "<UNSEAL_KEY_2>"           # original source share 2 of 3
vault operator unseal "<UNSEAL_KEY_3>"           # original source share 3 of 3
```

Wait until terminal 3 shows `post-unseal setup complete` and `vault is unsealed` before going on.

## Step 6 — verify the restored state on the target

```bash
export VAULT_ADDR="http://127.0.0.1:8300"

# The ORIGINAL root token from the source exists again in the restored data.
export VAULT_TOKEN="<SOURCE_ROOT_TOKEN>"
vault status                                     # Sealed: false, Version matches the source
vault secrets list -detailed | awk 'NR==1 || /^secret\//'
vault policy list                                # snapshot-operator is back
vault kv metadata get -format=json secret/snap-demo/note \
  | grep -E '"(current_version|created_time|deletion_time)"' || true   # version 1, not deleted

# The temporary bootstrap root token was overwritten by the restore and no longer exists.
VAULT_TOKEN="<TEMP_ROOT_TOKEN>" vault token lookup   # Code: 403, permission denied (expected)

# The operator token saved before the snapshot works again on the restored target.
export VAULT_TOKEN="$(cat /tmp/snap-ops-token)"
bash ../../verify.sh
```

Only metadata is printed — never use `vault kv get` against restored data in shared terminals.

## Step 7 — rotate / revoke / tear down

Token and lease revocation, snapshot-encryption key rotation, policy deletion and target
destruction are in [`../../rotate-revoke.md`](../../rotate-revoke.md). To tear the lab down now:

```bash
unset VAULT_ADDR VAULT_TOKEN
# Ctrl+C in terminal 3 (the target); terminal 1 (the source) is already stopped.
rm -rf /tmp/vault-snap-lab /tmp/snap-ops-token
```

## What just happened

- **All-or-nothing rollback:** the restored target has the source's state at snapshot time. The
  `vault kv delete` made after the snapshot is gone — the secret metadata is back at version 1.
- **Fresh target + `-force`:** the documented restore path initializes a brand-new cluster and
  forces the snapshot over it, bypassing the seal-key consistency check that would otherwise
  reject a target with different unseal keys.
- **Original keys still own the data:** the barrier in the snapshot is the source's barrier, so
  only the original three shares could unseal the target. The temporary target keys became
  useless the moment the restore was installed.
- **Tokens travel with the snapshot:** the original root token and the snapshot-operator token
  both exist again. That is exactly why snapshots are crown-jewel data and why the operator token
  is short-lived (`-ttl=30m`, `-max-ttl=2h`).
- **Least privilege in action:** with the operator token, `sys/policy` is `[deny]` and only the
  two snapshot endpoints plus membership read are granted, so the backup identity can copy data
  out and restore it, but cannot read or change secrets.
