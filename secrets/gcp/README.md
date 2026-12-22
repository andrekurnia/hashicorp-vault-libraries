# GCP secrets engine — short-lived GCP access tokens and service account keys

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ (the `gcp` secrets engine and rolesets are bundled with Vault in every supported release)

## What it is

The `gcp` secrets engine manages GCP service accounts on behalf of an application. You define a **roleset** (`gcp/roleset/<name>`) that names a GCP project, the IAM `bindings` the roleset's service account should hold, and the kind of secret it hands out:

| `secret_type` | Endpoint the app reads | What it receives | Lifetime |
| --- | --- | --- | --- |
| `access_token` (default) | `gcp/roleset/<name>/token` | OAuth2 access token for the roleset's service account | Fixed ~1 hour, non-renewable, non-revocable — keep it short, there is nothing to revoke |
| `service_account_key` | `gcp/roleset/<name>/key` | JSON service account key for the roleset's service account | Lease bounded by `gcp/config` `ttl` (1h) / `max_ttl` (4h); renewable |

Vault authenticates to GCP with a root service account key stored in `gcp/config` (the `credentials` field) and calls GCP IAM APIs to create the roleset's service account, apply its bindings and mint secrets. The root key can be rotated with `vault write -f gcp/config/rotate-root`.

## When to use it / When NOT to use it

**Use it when**

- A workload outside GCP (or in a different project) needs on-demand GCP access scoped to a small set of IAM bindings, and you want the credentials to expire without anyone storing a key file.
- You want short-lived OAuth2 access tokens (`access_token`) or leased service account keys (`service_account_key`) issued per roleset, one roleset per workload.
- You need Vault to keep the long-lived service account key out of application configs.

**Do not use it when**

- The workload runs on GCP compute (GCE, GKE, Cloud Run, Cloud Functions) and can use attached service accounts or Workload Identity. Those are shorter-lived and need no Vault hop.
- You need the service account key to live longer than a few hours. Long-lived keys are exactly what this engine avoids; rotate the roleset or use access tokens instead.
- The Vault server cannot reach Google IAM / OAuth endpoints; creating rolesets and issuing secrets both call GCP.
- You want a service account key for humans to download manually — that is a baseline anti-pattern here.

## How it works

```
 app ──(Vault token)──► GET gcp/roleset/app-token/token
                           │          policy gcp-access-token-app: read
                           ▼
                 Vault signs in to GCP with gcp/config credentials
                           │
                           ├─ roleset app-token: project + bindings (BigQuery dataViewer on one dataset)
                           │  service account created when the roleset is created
                           ▼
                 GCP IAM: generate OAuth2 access token (~1h, fixed)
                           │
         ◄── access_token        (key path: GET gcp/roleset/app-key/key → leased service account key)
```

- `gcp/config` holds the root credential and the **default and maximum TTL for service account keys** (`ttl` 1h, `max_ttl` 4h). Rolesets have no TTL fields of their own; the key TTLs come from `gcp/config` and the mount's lease tuning.
- `gcp/roleset/<name>` binds a roleset to one project and an HCL/JSON `bindings` document. Updating a roleset's bindings revokes secrets generated under it, so edit deliberately.
- Reading `gcp/roleset/<name>/token` (a `GET`, hence `read` capability) returns a fresh access token. Reading `gcp/roleset/<name>/key` returns a service account key under a lease.
- The roleset's service account, its bindings and the root config stay in Vault and GCP; the application only ever receives the derived secret.

## Prerequisites

- Vault OSS 1.15+; `vault` CLI on `PATH`; `jq` optional.
- A throwaway `vault server -dev` instance is enough for the local steps (enable, policy, scoped token, capability checks).
- Configuring the engine requires a **non-production** GCP project and:
  - a GCP service account for Vault whose key JSON is written to `gcp/config` and whose IAM roles allow managing service accounts, project IAM bindings and service account keys in the target project (for example Service Account Admin plus Project IAM Admin, scoped as tightly as your setup permits),
  - the GCP APIs for IAM, resource manager and any target service (BigQuery in the sample bindings) enabled,
  - outbound HTTPS from Vault to Google endpoints.
- Writing `gcp/config`, creating a roleset and issuing secrets all call GCP and fail against an unconfigured dev server; they are isolated in a provider-configured reference section in the walkthrough.

## Step-by-step walkthrough

Full copy-paste steps are in [`examples/basic/README.md`](examples/basic/README.md). In summary, from the repository root:

```bash
# 1. Application policies: one roleset each, one endpoint each
vault policy write gcp-access-token-app secrets/gcp/policies/gcp-access-token-app.hcl
vault policy write gcp-sa-key-app secrets/gcp/policies/gcp-sa-key-app.hcl

# 2. Enable the engine with explicit mount TTL bounds
vault secrets enable -path=gcp -default-lease-ttl=1h -max-lease-ttl=24h gcp

# 3. (Provider-configured, not on dev) root credential and rolesets
vault write gcp/config credentials=@"<GCP_CREDENTIALS_FILE>" ttl=1h max_ttl=4h
vault write gcp/roleset/app-token @secrets/gcp/config/roleset-access-token.json
vault write gcp/roleset/app-key @secrets/gcp/config/roleset-sa-key.json

# 4. Mint narrowly scoped tokens and check capabilities
vault token create -policy=gcp-access-token-app -ttl=15m -display-name=gcp-access-token-app -field=token
```

Files used:

- [`policies/gcp-access-token-app.hcl`](policies/gcp-access-token-app.hcl) — `read` on `gcp/roleset/app-token/token` only.
- [`policies/gcp-sa-key-app.hcl`](policies/gcp-sa-key-app.hcl) — `read` on `gcp/roleset/app-key/key` only.
- [`config/config-root.json`](config/config-root.json) — placeholder payload for `gcp/config` (`credentials`, `ttl` 1h, `max_ttl` 4h).
- [`config/bindings-app.hcl`](config/bindings-app.hcl) — the IAM bindings document (BigQuery `roles/bigquery.dataViewer` on one dataset).
- [`config/roleset-access-token.json`](config/roleset-access-token.json) — `access_token` roleset with `token_scopes`.
- [`config/roleset-sa-key.json`](config/roleset-sa-key.json) — `service_account_key` roleset.

## Verification

[`verify.sh`](verify.sh) is read-only and never reads a key or token from the roleset endpoints:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash secrets/gcp/verify.sh
```

Expected output shape on the local walkthrough (no GCP config):

```
== GCP secrets engine mount ==
[OK] gcp/ mount present
Path  Type  Accessor  Default TTL  Max TTL  ...
gcp/  gcp   gcp_xxxx  1h           24h      ...
== Root config metadata (credentials are never returned) ==
[INFO] gcp/config not configured (expected on the local walkthrough; needs a non-production GCP project)
== Capability probes for current token ==
  gcp/roleset/app-token/token   -> [read]
  gcp/roleset/app-key/key       -> [read]
  gcp/roleset/app-token         -> deny
  gcp/config                    -> deny
All gcp checks completed.
```

Once `gcp/config` exists, the script also lists rolesets and prints their metadata: `secret_type`, `service_account_email`, `service_account_project`, `bindings` and `token_scopes`.

## Rotation and revocation

- **Rotate root credential:** `vault write -f gcp/config/rotate-root` creates a new key for the root service account, updates Vault and deletes the old key. Valid only when `gcp/config` was configured with `credentials`.
- **Rotate a roleset's service account:** `vault write -f gcp/roleset/<name>/rotate` replaces the roleset's service account; per the API docs this can be used to invalidate old secrets generated by the roleset.
- **Rotate a roleset's access-token key without replacing the account:** `vault write -f gcp/roleset/<name>/rotate-key` (valid for `access_token` rolesets only) rotates the key Vault uses to generate access tokens; it does not recreate the service account.
- **Revoke leases:** `vault lease revoke <LEASE_ID>` or `vault lease revoke -prefix gcp/roleset/app-key/key`. Access tokens issued by `/token` are non-renewable, non-revocable, fixed ~1h; keep them short and do not rely on revocation for them.
- **Remove resources:** `vault delete gcp/roleset/app-token`, `vault delete gcp/roleset/app-key`, `vault secrets disable gcp/`, `vault policy delete gcp-access-token-app gcp-sa-key-app`, `vault token revoke`.

All destructive commands with expected results are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `gcp/config` write fails with a credentials or permission error | Placeholder or malformed service account key JSON, or the root account lacks IAM permissions | Pass the real key JSON (`credentials=@<GCP_CREDENTIALS_FILE>`) for a non-production account with service account and IAM admin rights |
| Roleset write fails with "bindings" or "project" error | `bindings` is not valid HCL/JSON, or `project` is missing | Use the payloads in `config/`; both `project` and `bindings` are required |
| Roleset write fails with "token_scopes" error | `token_scopes` supplied on a `service_account_key` roleset (allowed only for `access_token`) | Remove `token_scopes` from `roleset-sa-key.json` |
| Changing bindings silently breaks an app | Updating bindings revokes secrets generated under the roleset | Treat bindings edits as a rotation event and re-issue credentials |
| Cannot change `secret_type` or `project` on an existing roleset | Those fields are immutable after creation | Delete and recreate the roleset (`vault delete gcp/roleset/<name>`) |
| `service account key` leases longer than expected | Key TTL comes from `gcp/config` `ttl`/`max_ttl`, not from the roleset | Set `ttl` and `max_ttl` in `gcp/config` and keep the mount `max_lease_ttl` tight |
| `permission denied` reading `gcp/roleset/.../token` | Token policy missing or names another roleset | `vault token capabilities gcp/roleset/app-token/token` with the app token — expect `[read]` |

## Security notes

- **Prefer `access_token` rolesets.** They return fixed ~1h OAuth2 tokens that are never stored; `service_account_key` rolesets hand out a key file, which is closer to a long-lived secret, so keep `gcp/config` `ttl`/`max_ttl` short (1h / 4h here).
- **Bindings are the real permission boundary.** The sample bindings grant `roles/bigquery.dataViewer` on one dataset. Avoid project-wide `roles/owner` or `roles/editor`; bind per resource.
- **One policy per roleset endpoint.** Each app policy grants `read` on exactly one secret path; roleset management, `gcp/config` and `rotate-root` stay operator-only.
- **Roleset writes revoke existing secrets.** Updating bindings invalidates credentials already issued under the roleset; that is a safety feature and should be planned as rotation.
- **Root credential stays in Vault.** `vault read gcp/config` never returns `credentials`; `rotate-root` replaces the key and deletes the old one.
- **Audit everything.** Route Vault audit logs to your SIEM; secret responses are HMAC'd by default.
- **Read-only verification.** `verify.sh` inspects config/roleset metadata and capabilities only; it never calls `gcp/roleset/*/key` or `gcp/roleset/*/token`.

## Related

- [`../aws/README.md`](../aws/README.md) and [`../azure/README.md`](../azure/README.md) — the same dynamic-credential pattern for other clouds.
- [`../../auth/gcp/README.md`](../../auth/gcp/README.md) — GCP IAM as a way to log *in* to Vault.
- [`../database/README.md`](../database/README.md) — dynamic database credentials with the same lease model.
- [`../../vault-core/README.md`](../../vault-core/README.md) — policies, tokens and leases.
- [`../../integrations/cicd/README.md`](../../integrations/cicd/README.md) — pipelines consuming short-lived cloud credentials.
