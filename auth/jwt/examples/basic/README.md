# JWT auth method — basic walkthrough (fully offline)

Ordered, copy-paste walkthrough for the `auth/jwt/` folder. Run every block from the `auth/jwt/`
folder of this repository (`cd auth/jwt`) with the `vault` CLI and `openssl` on `PATH` (Git Bash on
Windows and every Linux/macOS shell include `openssl`). Everything runs against a **throwaway
in-memory dev server** (`vault server -dev`, in-memory, local development only) and a **self-minted
RS256 JWT** — no cluster, no CI platform, no network access is required.

In production the JWT is minted by your CI platform and Vault is configured with `jwks_url` or
`oidc_discovery_url` (see [`config/jwt-auth-config.json`](../../config/jwt-auth-config.json)); this
walkthrough uses static `jwt_validation_pubkeys` so it works offline.

## 1. Start the dev server and point the CLI at it

```bash
# Terminal 1: in-memory dev server. DEV MODE ONLY: unsealed, in-memory storage.
vault server -dev -dev-root-token-id="<ROOT_TOKEN>" -dev-listen-address="127.0.0.1:8200"
```

```bash
# Terminal 2: operator environment for the setup commands.
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
vault status
```

Expected: `Sealed false`, `Storage type inmem`.

## 2. Enable and tune the JWT auth mount

```bash
# Enable at auth/jwt/ with explicit default and max lease TTLs.
vault auth enable jwt
vault auth tune -default-lease-ttl=10m -max-lease-ttl=30m jwt/

vault auth list -detailed | awk 'NR<=2 || /^jwt\//'
```

Expected: `jwt/` listed with `default_lease_ttl` `10m0s` (600s) and `max_lease_ttl` `30m0s`
(1800s), matching the role's `token_ttl` and `token_max_ttl`.

## 3. KV v2 mount, one placeholder secret and the policies

```bash
vault secrets enable -path=secret -version=2 -default-lease-ttl=1h -max-lease-ttl=24h kv \
  || vault secrets tune -default-lease-ttl=1h -max-lease-ttl=24h secret/
vault kv put secret/ci/config registry="https://<CI_REGISTRY>" cache_bucket="<CACHE_BUCKET>"

# ci-config-reader - read-only KV consumer attached to tokens issued by role "ci-deploy"
# jwt-login         - permits auth/jwt/login from an already-tokenized caller (tests/bootstrap)
vault policy write ci-config-reader policies/ci-config-reader.hcl
vault policy write jwt-login policies/jwt-login.hcl

vault policy list
```

## 4. Create a throwaway signing key pair (stands in for the CI platform's key)

```bash
# umask 077: the private key is readable only by you; it stays in /tmp/jwt-demo.
umask 077
mkdir -p /tmp/jwt-demo
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out /tmp/jwt-demo/private.pem
openssl pkey -in /tmp/jwt-demo/private.pem -pubout -out /tmp/jwt-demo/public.pem
ls -l /tmp/jwt-demo
```

Expected: `private.pem` and `public.pem` created. Only `public.pem` is ever given to Vault.

## 5. Configure JWT auth with the public key (offline)

```bash
# jwt_validation_pubkeys=@file reads the PEM from disk; the key is parsed locally, no network.
vault write auth/jwt/config \
  jwt_validation_pubkeys=@/tmp/jwt-demo/public.pem \
  bound_issuer="https://ci.example.internal" \
  jwt_supported_algs="RS256" \
  default_role="ci-deploy"

# Read back non-sensitive config fields only (the key list is never printed here).
vault read -format=json auth/jwt/config \
  | grep -E '"(bound_issuer|default_role|jwt_supported_algs|oidc_discovery_url|jwks_url)"'
```

Expected: `"bound_issuer": "https://ci.example.internal"`, `"default_role": "ci-deploy"`,
`"jwt_supported_algs": ["RS256"]`.

Production variant (needs network from Vault to the issuer at config-write time):

```bash
# Same shape as config/jwt-auth-config.json; Vault fetches the JWKS live on write.
vault write auth/jwt/config - < config/jwt-auth-config.json
```

## 6. Create role `ci-deploy`

The role only accepts JWTs whose `aud` contains `vault`, whose `ref` is `refs/heads/main` and
whose `repository` is `example-org/example-repo` — change those two bound claims to your own
repository before using this for real.

```bash
# Same payload as config/jwt-role-ci-deploy.json, sent as JSON on stdin.
vault write auth/jwt/role/ci-deploy - < config/jwt-role-ci-deploy.json
vault read auth/jwt/role/ci-deploy
```

Equivalent with CLI flags (use one or the other):

```bash
vault write auth/jwt/role/ci-deploy \
  role_type=jwt user_claim=sub \
  bound_audiences="vault" \
  bound_claims='{"ref":"refs/heads/main","repository":"example-org/example-repo"}' \
  claim_mappings='{"job":"ci_job"}' \
  token_policies="ci-config-reader" \
  token_ttl=10m token_max_ttl=30m
```

Expected role fields: `role_type jwt`, `user_claim sub`, `bound_audiences [vault]`, `bound_claims`
with `ref` and `repository`, `claim_mappings` `job -> ci_job`, `token_policies [ci-config-reader]`,
`token_ttl 10m`, `token_max_ttl 30m`.

## 7. Mint a short-lived RS256 JWT (stands in for the CI platform)

The JWT is assembled from base64url(header).base64url(payload) signed with RSASSA-PKCS1-v1_5
SHA-256 (that is what `openssl dgst -sha256 -sign` produces).

```bash
# Helper: base64 without padding, URL-safe alphabet.
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

NOW="$(date +%s)"
EXP="$((NOW + 300))"

# Header and payload (the payload carries the claims the role binds).
HEADER="$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | b64url)"
PAYLOAD="$(printf '{"iss":"https://ci.example.internal","sub":"repo:example-org/example-repo:ref:refs/heads/main","aud":["vault"],"ref":"refs/heads/main","repository":"example-org/example-repo","job":"deploy","iat":%s,"exp":%s}' "$NOW" "$EXP" | b64url)"

# Sign header.payload with the throwaway private key (never echoed).
UNSIGNED="$HEADER.$PAYLOAD"
SIGNATURE="$(printf '%s' "$UNSIGNED" | openssl dgst -sha256 -sign /tmp/jwt-demo/private.pem | b64url)"

export CI_JWT="$UNSIGNED.$SIGNATURE"
printf 'JWT assembled: %s segments, length %s\n' "$(printf '%s' "$CI_JWT" | awk -F. '{print NF}')" "${#CI_JWT}"
```

Expected: `JWT assembled: 3 segments, length ...`.

## 8. Log in with the JWT and use the issued token

```bash
# Exchange the signed JWT for a short-lived Vault token (10m TTL, capped at 30m).
vault write -field=token auth/jwt/login role=ci-deploy jwt="$CI_JWT" > /tmp/jwt-demo/ci-token
chmod 600 /tmp/jwt-demo/ci-token
export CI_TOKEN="$(cat /tmp/jwt-demo/ci-token)"

# Metadata only: TTL, policies, and the mapped claim (job -> ci_job).
vault token lookup -format=json "$CI_TOKEN" \
  | grep -E '"(display_name|policies|ttl|renewable|explicit_max_ttl|type|num_uses|role|ci_job)"'

# Use the token: read-only access to the CI config secret.
VAULT_TOKEN="$CI_TOKEN" vault kv get secret/ci/config

# Confirm the boundary: no write access.
VAULT_TOKEN="$CI_TOKEN" vault kv put secret/ci/config cache_bucket="other" || echo "write denied as expected"
```

Expected: `"policies"` contains `ci-config-reader` and `default`; `"ttl"` at most `600`;
`"ci_job": "deploy"` appears (mapped from the `job` claim); the read succeeds; the write prints
`permission denied` and `write denied as expected`.

## 9. Negative checks: audience, bound claims, expiry, signature

```bash
# 9a. Wrong audience: role requires "vault", this JWT says "other".
PAYLOAD_AUD="$(printf '{"iss":"https://ci.example.internal","sub":"ci-job","aud":["other"],"ref":"refs/heads/main","repository":"example-org/example-repo","job":"deploy","iat":%s,"exp":%s}' "$NOW" "$EXP" | b64url)"
SIG_AUD="$(printf '%s' "$HEADER.$PAYLOAD_AUD" | openssl dgst -sha256 -sign /tmp/jwt-demo/private.pem | b64url)"
vault write -field=token auth/jwt/login role=ci-deploy jwt="$HEADER.$PAYLOAD_AUD.$SIG_AUD" \
  || echo "audience mismatch rejected as expected"

# 9b. Wrong bound claim: a feature branch instead of refs/heads/main.
PAYLOAD_REF="$(printf '{"iss":"https://ci.example.internal","sub":"ci-job","aud":["vault"],"ref":"refs/heads/feature-x","repository":"example-org/example-repo","job":"deploy","iat":%s,"exp":%s}' "$NOW" "$EXP" | b64url)"
SIG_REF="$(printf '%s' "$HEADER.$PAYLOAD_REF" | openssl dgst -sha256 -sign /tmp/jwt-demo/private.pem | b64url)"
vault write -field=token auth/jwt/login role=ci-deploy jwt="$HEADER.$PAYLOAD_REF.$SIG_REF" \
  || echo "bound claim mismatch rejected as expected"

# 9c. Expired JWT: exp ten minutes in the past.
EXP_OLD="$((NOW - 600))"
PAYLOAD_EXP="$(printf '{"iss":"https://ci.example.internal","sub":"ci-job","aud":["vault"],"ref":"refs/heads/main","repository":"example-org/example-repo","job":"deploy","iat":%s,"exp":%s}' "$((NOW - 900))" "$EXP_OLD" | b64url)"
SIG_EXP="$(printf '%s' "$HEADER.$PAYLOAD_EXP" | openssl dgst -sha256 -sign /tmp/jwt-demo/private.pem | b64url)"
vault write -field=token auth/jwt/login role=ci-deploy jwt="$HEADER.$PAYLOAD_EXP.$SIG_EXP" \
  || echo "expired JWT rejected as expected"

# 9d. Tampered signature: the last two characters of the signature are dropped.
vault write -field=token auth/jwt/login role=ci-deploy jwt="$UNSIGNED.${SIGNATURE%??}" \
  || echo "bad signature rejected as expected"
```

Expected: each attempt fails with a Vault error (`error validating token: ...` or
`error validating claims: ...`) followed by the matching `... rejected as expected` line. Vault
returns the reasons in the response body: audience mismatch, bound-claim mismatch, expired token,
signature verification failure.

## 10. Revoke and verify

```bash
# Revoke the issued token and delete the throwaway signing key.
vault token revoke "$CI_TOKEN"
rm -rf /tmp/jwt-demo

# Read-only verification of mount, policy, config, role and metadata.
bash verify.sh
```

Expected: `Success! Revoked token ...`, then `verify.sh` prints `[OK]` lines. Full rotation and
teardown are in [`../../rotate-revoke.md`](../../rotate-revoke.md).

## What just happened

- Vault never saw a Vault credential from the "CI job". It verified the JWT signature locally with
  the configured public key (`jwt_validation_pubkeys`), checked `iss` against `bound_issuer`, `aud`
  against `bound_audiences`, `ref` and `repository` against `bound_claims`, and `exp`/`nbf` with
  leeway.
- Only a JWT minted by the expected issuer, for audience `vault`, for the exact repository and
  branch got a token — valid for `10m`, renewable up to `30m`, carrying only `ci-config-reader` and
  `default`. The `job` claim was copied into token metadata as `ci_job` (visible in audit logs).
- Blast radius: a leaked Vault token reads one KV secret for at most 30 minutes; a leaked JWT can
  only mint that same token while it is unexpired and only with matching claims.

## Verify

```bash
bash verify.sh
```

See [`../../verify.sh`](../../verify.sh) for each read-only check.

## Rotate / revoke / tear down

Key rotation (overlapping `jwt_validation_pubkeys` or issuer-side JWKS rotation), role updates,
token and lease revocation and full teardown are in [`../../rotate-revoke.md`](../../rotate-revoke.md).
