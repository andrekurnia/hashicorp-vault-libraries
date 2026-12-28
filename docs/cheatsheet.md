# Vault CLI cheat sheet

One page of the commands used across this repository. Placeholders only: `<VAULT_ADDR>` is the
address of a cluster you control, `<ROOT_TOKEN>` / `<APP_TOKEN>` are tokens from your own
environment. Never paste real tokens into files, issues or shell history.

For *which* auth method or secrets engine to use, see [decision-matrix.md](decision-matrix.md).

## Environment and session

```bash
export VAULT_ADDR="<VAULT_ADDR>"        # local dev example: http://127.0.0.1:8200
export VAULT_TOKEN="<ROOT_TOKEN>"       # or log in with an auth method below
vault status                            # initialized / sealed / HA mode
vault version
vault token lookup                      # who am I: policies, TTL, accessor
vault token lookup -accessor <ACCESSOR> # inspect a token without handling its value
vault token capabilities secret/data/app/config   # read | deny | ...
vault login -method=oidc                # browser SSO login (human)
vault login -method=userpass username="<USERNAME>"   # prompts for the password
```

## Throwaway local dev server (in-memory, local development only)

```bash
# IN-MEMORY, LOCAL DEVELOPMENT ONLY — every policy, secret and token disappears on exit.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

## KV v2 — versioned static secrets

```bash
# A fresh dev server already has KV v2 at secret/; enable it on a new cluster or tune the existing mount.
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/

vault kv put secret/app/config username="app" password="changeme"   # placeholder values only
vault kv get secret/app/config
vault kv get -field=username secret/app/config
vault kv patch secret/app/config timeout="30s"     # add or update one key (add cas=<N> for CAS)
vault kv metadata get secret/app/config             # versions, custom_metadata, TTLs
vault kv list secret/app/
vault kv rollback -version=1 secret/app/config
vault kv delete secret/app/config                   # soft delete (latest version)
vault kv undelete -version=<N> secret/app/config
vault kv destroy -versions=<N> secret/app/config    # permanent — cannot be undone
vault kv metadata put -max-versions=10 -delete-version-after="720h" secret/app/config
```

## Policies

```bash
vault policy write app-read-config policies/app-read-config.hcl
vault policy list
vault policy read app-read-config
vault policy fmt policies/app-read-config.hcl       # canonical formatting; needs no server
vault policy delete app-read-config
```

## Auth methods

```bash
vault auth list
vault auth enable approle
vault auth tune -default-lease-ttl=1h -max-lease-ttl=24h approle/
vault auth disable approle/

# AppRole: role, role-id, single-use secret-id, login
vault write auth/approle/role/app token_ttl=15m token_max_ttl=1h token_policies=app-read-config
vault read auth/approle/role/app/role-id
vault write -f -field=secret_id auth/approle/role/app/secret-id
vault write auth/approle/login role_id="<ROLE_ID>" secret_id="<SECRET_ID>"

# Kubernetes: bind a service account + namespace to a role
vault write auth/kubernetes/role/app \
  bound_service_account_names=app bound_service_account_namespaces=app \
  policies=app-read-config ttl=15m max_ttl=1h

# JWT / OIDC: configure the issuer and bind claims to a role
vault write auth/jwt/config oidc_discovery_url="<ISSUER_URL>"
vault write auth/jwt/role/ci role_type=jwt bound_audiences="<AUDIENCE>" \
  user_claim=sub token_policies=app-read-config token_ttl=15m token_max_ttl=1h
```

## Secrets engines

```bash
vault secrets list
vault secrets enable -path=database database
vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h database/
vault secrets disable database/          # unmounts the engine and revokes its leases
```

Dynamic credentials and short-lived material (examples are placeholders):

```bash
vault read database/creds/app-role                  # short-lived username + password
vault read aws/creds/app-role                       # short-lived cloud credentials
vault write pki/issue/app-role common_name="app.example.internal" ttl="24h"
vault write transit/encrypt/app plaintext="<BASE64_PLAINTEXT>"
vault write transit/decrypt/app ciphertext="<CIPHERTEXT>"
vault write -f auth/approle/role/app/secret-id      # response-wrap in production: -wrap-ttl=60s
```

## Tokens and leases

```bash
vault token create -policy=app-read-config -ttl=15m -display-name=app-token
vault token renew <TOKEN_OR_ACCESSOR>
vault token revoke <TOKEN_OR_ACCESSOR>
vault token revoke -mode=orphan <ACCESSOR>
vault lease lookup <LEASE_ID>             # issue_time, expire_time, renewable
vault lease renew <LEASE_ID>
vault lease revoke <LEASE_ID>
vault lease revoke -prefix database/creds/app-role
```

## Operations

```bash
vault operator init                          # prints unseal shares + initial root token; store offline
vault operator unseal <UNSEAL_KEY>           # repeat until the threshold is reached
vault operator seal
vault operator rekey -init -key-shares=5 -key-threshold=3
vault operator rotate                        # rotate the storage encryption key
vault operator raft list-peers
vault operator raft snapshot save backup.snap    # contains encrypted data; protect the file
vault operator raft snapshot restore backup.snap
vault audit enable file file_path=/var/log/vault/audit.log
vault audit list
```

## Quick troubleshooting

| Symptom | Likely cause | First command |
|---|---|---|
| `permission denied` (403) | Path not granted or wrong KV v2 path | `vault token capabilities <path>` — KV v2 needs `secret/data/<key>` and `secret/metadata/<key>` |
| `Vault is sealed` | Cluster sealed, or auto-unseal backend unreachable | `vault status`, then `vault operator unseal <UNSEAL_KEY>` |
| `missing client token` | No token exported or logged in | `export VAULT_TOKEN="<ROOT_TOKEN>"` or `vault login ...` |
| `path is already in use` when enabling `secret/` | Dev server default mount or existing mount | `vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/` |
| `Code: 403` after `vault token revoke` | Expected — the token is dead | `vault token lookup` (with another token) to confirm |
| Lease expired unexpectedly | TTL shorter than expected, or max TTL reached | `vault lease lookup <LEASE_ID>` |

## Where to go next

- [README.md](../README.md) — repository overview and quick start
- [decision-matrix.md](decision-matrix.md) — choose an auth method, secrets engine or delivery path
- [use-cases/README.md](../use-cases/README.md) — tiered end-to-end playbooks (`C1.x`, `M1.x`, `H1.x`)
- Topic folder for your engine: [secrets/kv](../secrets/kv/README.md), [secrets/pki](../secrets/pki/README.md),
  [secrets/transit](../secrets/transit/README.md), [secrets/database](../secrets/database/README.md)
