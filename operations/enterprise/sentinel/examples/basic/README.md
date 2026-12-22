# Sentinel — basic walkthrough (Vault Enterprise EGP and RGP)

> **Scope and safety:** this walkthrough runs against a Vault Enterprise cluster you own (dev or lab). It writes demo ACL policies, two RGPs and one EGP, enables/seeds a KV v2 demo mount, and creates short-lived tokens. Every value below is a placeholder (`changeme`, `<ROOT_TOKEN>`, …); never paste real production secrets or the root token into shell history or files. All paths are relative to `operations/enterprise/sentinel/`; run the commands from `examples/basic/`.

**Prerequisite:** a **Vault Enterprise** licensed cluster (or HCP Vault Dedicated) with the `Sentinel` feature in `sys/license/status`, and the Vault CLI pointed at it. Sentinel is included with Vault Enterprise; no extra module or flag is needed. Also install `jq` for one JSON extraction and, optionally, the standalone `sentinel` CLI for offline tests.

## Prerequisites

- Vault Enterprise cluster with a valid license, reachable at `<VAULT_ADDR>`.
- The Vault CLI on `PATH` (the walkthrough reads `VAULT_ADDR`, `VAULT_CACERT`, `VAULT_TOKEN`).
- KV v2 enabled at `secret/` (the dev server default) — Step 3 makes sure of it with explicit TTLs.
- `jq` (used once to extract a token accessor without printing the token).
- Optional: `sentinel` CLI for `sentinel test` (Step 5).
- ACL policy files used below: [`../../policies/sentinel-admin.hcl`](../../policies/sentinel-admin.hcl), [`../../policies/prod-data-admin.hcl`](../../policies/prod-data-admin.hcl), [`../../policies/app-readonly.hcl`](../../policies/app-readonly.hcl), [`../../policies/token-minter.hcl`](../../policies/token-minter.hcl).

## Step 1 — Confirm this is Vault Enterprise with Sentinel

```bash
vault version
# expect the output to end in "+ent" (for example: Vault v1.18.x+ent)

vault read -format=json sys/license/status | grep -o '"Sentinel"' | head -n 1
# expect: "Sentinel"
```

If `vault version` has no `+ent` suffix, or the license check prints nothing, stop here: Sentinel policies are silently ignored on the open-source edition.

## Step 2 — Set the operator context

```bash
export VAULT_ADDR="<VAULT_ADDR>"
# export VAULT_CACERT="<CA_CERT_PATH>"   # only if the cluster uses a private CA
export VAULT_TOKEN="<ROOT_TOKEN>"

vault status | grep -E 'Sealed|Version'
```

Root is used only for policy writes, mount setup, and minting demo tokens. Root tokens bypass Sentinel, so every demonstration below uses a **non-root** token.

## Step 3 — Ensure KV v2 at `secret/` with explicit TTLs, then seed demo data

```bash
vault secrets list -format=json | grep -q '"secret/"' \
  || vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv

vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/

# Placeholder-only demo values (never use real credentials in a walkthrough).
vault kv put secret/data/prod/payments/config api_key="changeme" endpoint="https://payments.example.internal"
vault kv put secret/data/prod/app/db username="app" password="changeme"
vault kv put secret/data/staging/payments/config api_key="changeme"
```

## Step 4 — Write the ACL policies

```bash
vault policy write sentinel-admin  ../../policies/sentinel-admin.hcl
vault policy write prod-data-admin ../../policies/prod-data-admin.hcl
vault policy write app-readonly ../../policies/app-readonly.hcl
vault policy write token-minter ../../policies/token-minter.hcl

vault policy list
```

`prod-data-admin` deliberately allows `delete` on production KV v2 paths; it exists to prove that the EGP blocks deletes the ACL layer would allow. Use `app-readonly` for real applications.

## Step 5 — Offline unit tests with the Sentinel CLI (optional, no cluster needed)

```bash
(cd ../../config && sentinel test)
```

`sentinel test` reads [`../../config/sentinel.hcl`](../../config/sentinel.hcl), the three `.sentinel` policies, and the JSON mocks under `config/test/<policy>/`. All cases should report `PASS`. The mocks cover: deleting prod data (deny), deleting prod metadata (deny), destroying a prod version (deny), reading prod (allow), deleting staging (allow), token TTL within 8h (allow), 24h TTL (deny), periodic token (deny), child token with `app-readonly` (allow), child token with `prod-data-admin` (deny), and the comma-separated string form of the policies field (allow).

## Step 6 — Install the EGP and both RGPs

```bash
vault write sys/policies/egp/deny-prod-delete \
  policy=@../../config/deny-prod-delete.sentinel \
  paths="secret/data/prod/*,secret/metadata/prod/*,secret/delete/prod/*,secret/undelete/prod/*,secret/destroy/prod/*" \
  enforcement_level=hard-mandatory

vault write sys/policies/rgp/restrict-token-ttl \
  policy=@../../config/restrict-token-ttl.sentinel \
  enforcement_level=hard-mandatory

vault write sys/policies/rgp/restrict-token-policies \
  policy=@../../config/restrict-token-policies.sentinel \
  enforcement_level=soft-mandatory

vault list sys/policies/egp
vault list sys/policies/rgp
```

The same three writes are wrapped in [`../../config/install-policies.sh`](../../config/install-policies.sh) if you prefer a script. Note the EGP is attached only to production paths — staging is intentionally left out.

## Step 7 — EGP: a delete the ACL allows is still denied

```bash
PROD_ADMIN_TOKEN="$(vault token create -policy=prod-data-admin -ttl=1h -renewable=false -field=token)"

# The ACL policy grants delete on secret/data/staging/* and the EGP is not attached there.
VAULT_TOKEN="$PROD_ADMIN_TOKEN" vault kv delete secret/data/staging/payments/config
# expect: success: deleted secret data/staging/payments/config

# The ACL policy also grants delete on secret/data/prod/*, but the EGP vetoes it.
VAULT_TOKEN="$PROD_ADMIN_TOKEN" vault kv delete secret/data/prod/payments/config || echo "denied as expected by hard-mandatory EGP"
# expect: a 403 error, then the echo line
```

## Step 8 — EGP: a hard-mandatory policy cannot be overridden

```bash
curl -s -o /dev/null -w "%{http_code}\n" \
  -X DELETE \
  -H "X-Vault-Token: $PROD_ADMIN_TOKEN" \
  -H "X-Vault-Policy-Override: true" \
  "$VAULT_ADDR/v1/secret/data/prod/payments/config"
# expect: 403 — the override header is ignored for hard-mandatory policies
```

## Step 9 — RGP: token TTL ceiling

```bash
# A 24h token that carries restrict-token-ttl is created by root (root bypasses
# Sentinel), but every request the token itself makes is then denied.
LONG_TOKEN="$(vault token create -policy=app-readonly -policy=restrict-token-ttl -ttl=24h -renewable=false -field=token)"
VAULT_TOKEN="$LONG_TOKEN" vault kv get -format=json secret/data/prod/app/db > /dev/null \
  || echo "denied as expected by restrict-token-ttl RGP"

# A 1h token within the 8h ceiling works normally.
APP_TOKEN="$(vault token create -policy=app-readonly -policy=restrict-token-ttl -ttl=1h -renewable=false -field=token)"
VAULT_TOKEN="$APP_TOKEN" vault kv get -format=json secret/data/prod/app/db > /dev/null \
  && echo "read allowed within TTL ceiling"
```

The secret value is sent to `/dev/null` on purpose so the value never lands in your terminal scrollback.

## Step 10 — RGP: policy allow-list for child tokens

```bash
# restrict-token-policies is soft-mandatory; the minter token holds both the
# token-minter ACL policy (with sudo on auth/token/create) and the RGP.
MINTER_TOKEN="$(vault token create -policy=token-minter -policy=restrict-token-policies -policy=app-readonly -ttl=1h -renewable=false -field=token)"

# Allowed: app-readonly is on the RGP allow-list.
VAULT_TOKEN="$MINTER_TOKEN" vault token create -policy=app-readonly -ttl=30m -renewable=false -field=accessor

# Denied: prod-data-admin is not on the allow-list, even though sudo would
# otherwise let this token request it.
VAULT_TOKEN="$MINTER_TOKEN" vault token create -policy=prod-data-admin -ttl=30m -renewable=false -field=accessor \
  || echo "denied as expected by restrict-token-policies RGP"

# Break-glass: soft-mandatory allows an audited override via the HTTP header.
OVERRIDE_ACCESSOR="$(curl -s \
  -X POST \
  -H "X-Vault-Token: $MINTER_TOKEN" \
  -H "X-Vault-Policy-Override: true" \
  -d '{"policies":["prod-data-admin"],"ttl":"30m","renewable":false}' \
  "$VAULT_ADDR/v1/auth/token/create" | jq -r '.auth.accessor')"
echo "override child token accessor: $OVERRIDE_ACCESSOR"
# only the accessor is printed; the child token itself is never echoed
```

## Step 11 — Least-privilege check and verification

```bash
# app-readonly can read only its own prefix and cannot touch policies or other paths.
VAULT_TOKEN="$APP_TOKEN" vault token capabilities secret/data/prod/app/db        # expect: read
VAULT_TOKEN="$APP_TOKEN" vault token capabilities secret/data/prod/payments/config  # expect: deny
VAULT_TOKEN="$APP_TOKEN" vault token capabilities sys/policies/egp/deny-prod-delete  # expect: deny

bash ../../verify.sh
```

[`../../verify.sh`](../../verify.sh) is read-only: it prints status, license feature names, policy metadata, mount TTLs, and `[OK]`/`[FAIL]`/`[SKIP]` lines only.

## Step 12 — Teardown

Sentinel policies are removed with `vault delete`; note that deleting the EGP detaches it from every path it was written to. Full cleanup, rotation, and verification-of-removal procedures are in [`../../rotate-revoke.md`](../../rotate-revoke.md).

```bash
# Revoke demo tokens (revoking a parent token also revokes its children).
vault token revoke "$LONG_TOKEN"
vault token revoke "$APP_TOKEN"
vault token revoke "$PROD_ADMIN_TOKEN"
vault token revoke "$MINTER_TOKEN"
vault token revoke -mode=accessor "$OVERRIDE_ACCESSOR"

# Remove the Sentinel policies.
vault delete sys/policies/egp/deny-prod-delete
vault delete sys/policies/rgp/restrict-token-ttl
vault delete sys/policies/rgp/restrict-token-policies

# Remove the demo ACL policies.
vault policy delete sentinel-admin
vault policy delete prod-data-admin
vault policy delete app-readonly
vault policy delete token-minter
```

Leave the `secret/` mount in place (it is usually the cluster's default KV mount); delete only the seeded demo paths if you want a clean slate.

## What just happened

- **Two enforcement layers, one decision.** ACL policies answered "which paths and capabilities" and Sentinel answered "under which conditions". Neither Sentinel policy granted anything: `prod-data-admin` alone allowed the delete, and the EGP turned it into a 403; `token-minter` alone (with sudo) allowed any child policy, and the RGP narrowed it to `app-readonly`.
- **EGPs bind to paths, RGPs bind to callers.** `deny-prod-delete` was attached to the five production KV v2 paths, so a delete on staging passed while the identical operation on prod failed. The two RGPs were attached to tokens by name (`-policy=restrict-token-ttl`, `-policy=restrict-token-policies`) and were checked on every request those tokens made — that is why the 24h token was created successfully by root yet could not read anything.
- **Enforcement levels matter.** `hard-mandatory` ignored the `X-Vault-Policy-Override: true` header on the EGP and on the TTL RGP; `soft-mandatory` let the minter break glass with the same header for child-token policies, at the cost of an audited override.
- **`rule when` scoping.** The RGPs use `main = rule when <cond>` so requests outside their scope (unauthenticated paths for the TTL RGP, non-token-create requests for the policy RGP) get an undefined `main`, which Vault treats as no decision rather than a deny.
- **Offline testing.** `sentinel test` exercised the policies against JSON mocks of `request` and `token` globals before they were written to the cluster, so deny and allow paths were checked without touching a live system.
- **Root bypasses everything.** Root wrote the policies and minted the over-TTL token; the guardrails only showed up when a non-root token made the request.

## Version notes to confirm

- Sentinel property names and available imports vary slightly across Enterprise versions; the policies here use only `request.path`, `request.operation`, `request.data`, `request.unauthenticated`, `token.creation_ttl_seconds`, `token.explicit_max_ttl_seconds`, `token.period_seconds`, and the `strings` import. Confirm against your version's Sentinel properties reference before extending them.
- The `-policy-override` CLI flag and the `X-Vault-Policy-Override: true` header both exist in current Enterprise releases; the walkthrough uses the header because it is documented for the HTTP API, and some CLI subcommands may not expose the flag.
- `LIST sys/policies/egp` returns both `keys` and `name_path_map` on recent versions; older versions may return only one of them. [`../../verify.sh`](../../verify.sh) reads only fields it tolerates missing.
- License feature names in `sys/license/status` differ by tier (for example `Sentinel` vs HCP feature names). If your output has no exact `"Sentinel"` string, check `vault read sys/license/status` manually and adjust the grep in the script's documentation, not the policy code.
