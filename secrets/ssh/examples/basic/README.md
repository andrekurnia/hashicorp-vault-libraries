# SSH secrets engine — basic walkthrough

Enable both SSH modes on a throwaway Vault server: a CA-mode mount that signs a throwaway demo public key into a short-lived certificate, and an OTP-mode mount that issues a single-use one-time password for a target IP. Write one least-privilege policy per mode and prove with capability checks that each scoped token can reach exactly one path. Everything here is local: no host is contacted and no login is attempted.

> **In-memory, local development only.** This walkthrough runs against a throwaway **in-memory dev server** (`vault server -dev`). Its storage, unseal key and root token live in RAM and vanish when you stop the process. Never point these steps at a shared or production cluster.

## Prerequisites

- Vault CLI 1.15+ on `PATH` (`vault version`).
- `ssh-keygen` from an OpenSSH client (ships with Git Bash, macOS and Linux) for the throwaway demo key and for inspecting the certificate.
- A POSIX shell (Git Bash on Windows works).
- `jq` is optional; the commands below use plain `grep`/`awk`.
- No Linux host, no `sshd` change and no `vault-ssh-helper` are needed for this walkthrough. The host-side snippets in `../../config/` (`vault-ssh-helper.hcl`, `pam.d-sshd-otp.conf`, `sshd_config-otp.conf`, `sshd_config-ca.conf`) are reference files only.

## Step 0 — Prepare two terminals

```bash
# From the repository root
cd secrets/ssh/examples/basic
unset VAULT_ADDR VAULT_TOKEN
```

## Step 1 — Start a throwaway Vault server (Terminal 1)

```bash
# Terminal 1 — IN-MEMORY, LOCAL DEVELOPMENT ONLY.
# Storage, unseal key and root token live in RAM and disappear on Ctrl+C.
vault server -dev -dev-listen-address="127.0.0.1:8200"
```

Leave Terminal 1 running. It prints an `Unseal Key` and a `Root Token`.

## Step 2 — Point the CLI at the dev server and set walkthrough variables (Terminal 2)

```bash
# Terminal 2
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"   # the root token printed by the dev server

# Walkthrough variables. TARGET_CIDR / TARGET_IP use the RFC 5737 documentation
# range so nothing real is referenced; replace them with your own lab values.
LINUX_USER="<LINUX_USER>"
TARGET_CIDR="203.0.113.0/24"
TARGET_IP="203.0.113.10"

vault status
```

`vault status` should report `Initialized true`, `Sealed false`.

## Step 3 — Write the application policies

```bash
vault policy write ssh-client-signer-app ../../policies/ssh-client-signer-app.hcl
vault policy write ssh-otp-app ../../policies/ssh-otp-app.hcl
vault policy list
```

- `ssh-client-signer-app`: `create` + `update` on `ssh-client-signer/sign/linux-admins` (certificate signing only).
- `ssh-otp-app`: `create` + `update` on `ssh-otp/creds/linux-otp` (OTP issuance only).

Signing and OTP issuance are `POST` operations on paths the SSH engine expects to be allowed with both `create` and `update`.

## Step 4 — Enable the two SSH mounts with explicit TTLs

```bash
vault secrets enable -path=ssh-client-signer -default-lease-ttl=10m -max-lease-ttl=24h ssh
vault secrets enable -path=ssh-otp -default-lease-ttl=5m -max-lease-ttl=15m ssh
vault secrets list -detailed | awk 'NR==1 || /^ssh-(client-signer|otp)\//'
```

The CA mount allows leases up to 24h (the sample role caps certificates at 2h). The OTP mount is capped at 15m, matching the role's `max_ttl`.

## Step 5 — CA mode: generate the CA and write the signing role

```bash
vault write ssh-client-signer/config/ca generate_signing_key=true
vault read -field=public_key ssh-client-signer/config/ca > /tmp/trusted-user-ca-keys.pem
awk '{print $1, substr($2,1,16) "..."}' /tmp/trusted-user-ca-keys.pem

vault write ssh-client-signer/roles/linux-admins @../../config/role-linux-admins.json
vault read ssh-client-signer/roles/linux-admins
```

- The `config/ca` write generates an RSA CA key pair inside Vault and returns only the **public** key. The private key never leaves Vault.
- `/tmp/trusted-user-ca-keys.pem` is the file you would copy to `TrustedUserCAKeys` on a host (see `../../config/sshd_config-ca.conf`); it contains public material only.
- The role is CA-backed (`key_type` `ca`), allows user certificates, limits them to `<LINUX_USER>` with `permit-pty,permit-port-forwarding`, and sets `ttl` 30m / `max_ttl` 2h.

## Step 6 — CA mode: mint a scoped signer token and sign a throwaway public key

```bash
vault token create \
  -policy=ssh-client-signer-app \
  -ttl=10m \
  -display-name=ssh-client-signer-app \
  -field=token > /tmp/ssh-signer-token
SIGNER_TOKEN="$(cat /tmp/ssh-signer-token)"

VAULT_TOKEN="$SIGNER_TOKEN" vault token capabilities ssh-client-signer/sign/linux-admins
VAULT_TOKEN="$SIGNER_TOKEN" vault token capabilities ssh-client-signer/roles/linux-admins
VAULT_TOKEN="$SIGNER_TOKEN" vault token capabilities ssh-client-signer/config/ca
```

Expected: `[create update]`, then `deny`, `deny`. Now create a throwaway key pair and have Vault sign its public half:

```bash
DEMO_KEY="/tmp/vault-ssh-demo-key"
rm -f "$DEMO_KEY" "$DEMO_KEY.pub" "$DEMO_KEY-cert.pub"
ssh-keygen -q -t ed25519 -N "" -C "vault-libraries-demo" -f "$DEMO_KEY"
# If ssh-keygen still prompts for a passphrase, press Enter twice for an empty one.

VAULT_TOKEN="$SIGNER_TOKEN" vault write -field=signed_key ssh-client-signer/sign/linux-admins \
  public_key=@"$DEMO_KEY.pub" \
  valid_principals="$LINUX_USER" \
  ttl=10m > "$DEMO_KEY-cert.pub"

ssh-keygen -Lf "$DEMO_KEY-cert.pub" | head -n 14
```

The certificate is written straight to a file rather than printed. `ssh-keygen -Lf` shows the certificate details: type `user certificate`, the signing CA, the `Principals` (`<LINUX_USER>`), the validity window (requested `ttl=10m`, capped by the role's 2h `max_ttl`) and the allowed extensions (`permit-pty`, `permit-port-forwarding`).

The throwaway private key never left `/tmp` and no real host was contacted. On a real host you would copy `$DEMO_KEY` and `$DEMO_KEY-cert.pub` to the user's `~/.ssh/` (named `<private-key>-cert.pub` so `ssh` presents it automatically) and run:

```bash
# Reference only — requires a host with config/sshd_config-ca.conf applied.
ssh -i /tmp/vault-ssh-demo-key -i /tmp/vault-ssh-demo-key-cert.pub "<LINUX_USER>@<TARGET_HOST>"
```

## Step 7 — OTP mode: write the role and issue a single-use OTP

```bash
vault write ssh-otp/roles/linux-otp \
  key_type=otp \
  default_user="$LINUX_USER" \
  allowed_users="$LINUX_USER" \
  cidr_list="$TARGET_CIDR" \
  port=22 \
  ttl=5m \
  max_ttl=15m
vault read ssh-otp/roles/linux-otp
```

The same payload with placeholders is in `../../config/role-linux-otp.json` for automation once you replace `<LINUX_USER>` and `<TARGET_CIDR>`.

```bash
vault token create \
  -policy=ssh-otp-app \
  -ttl=10m \
  -display-name=ssh-otp-app \
  -field=token > /tmp/ssh-otp-token
OTP_TOKEN="$(cat /tmp/ssh-otp-token)"

VAULT_TOKEN="$OTP_TOKEN" vault token capabilities ssh-otp/creds/linux-otp
VAULT_TOKEN="$OTP_TOKEN" vault token capabilities ssh-otp/roles/linux-otp

# The OTP is a live credential: write it to a file and never echo it.
VAULT_TOKEN="$OTP_TOKEN" vault write -field=key ssh-otp/creds/linux-otp \
  ip="$TARGET_IP" \
  username="$LINUX_USER" > /tmp/ssh-otp.txt
chmod 600 /tmp/ssh-otp.txt
test -s /tmp/ssh-otp.txt && echo "[OK] OTP issued (value stored in /tmp/ssh-otp.txt, not displayed)"
```

Expected capability results: `[create update]`, then `deny`. The OTP is bound to `($LINUX_USER, 203.0.113.10)` inside `203.0.113.0/24`, lives 5m (lease not renewable), and can be used once. On a real host with `vault-ssh-helper` configured (see `../../config/vault-ssh-helper.hcl`, `pam.d-sshd-otp.conf`, `sshd_config-otp.conf`) the user would paste it at the SSH password prompt; `vault ssh -role=linux-otp -mode=otp <LINUX_USER>@<TARGET_IP>` automates the same exchange.

## Step 8 — Verify

Run the read-only verification script. It checks both mounts, both policies, both role definitions, the CA public key prefix and capability probes, and never signs, never issues OTPs and never prints secrets:

```bash
bash ../../verify.sh
```

Every check should print `[OK]` (or `[INFO]` for a role you have not created yet), and the script ends with `All ssh checks completed.` Full expectations are in the Verification section of [`../../README.md`](../../README.md).

## Step 9 — Rotate, revoke and tear down

Rotation of the CA key pair, lease/token revocation and full teardown are in [`../../rotate-revoke.md`](../../rotate-revoke.md). For a quick cleanup after this walkthrough:

```bash
vault token revoke "$SIGNER_TOKEN"
vault token revoke "$OTP_TOKEN"
vault lease revoke -prefix ssh-otp/creds/linux-otp
rm -f /tmp/ssh-signer-token /tmp/ssh-otp-token /tmp/ssh-otp.txt \
      /tmp/trusted-user-ca-keys.pem /tmp/vault-ssh-demo-key /tmp/vault-ssh-demo-key.pub \
      /tmp/vault-ssh-demo-key-cert.pub
vault delete ssh-client-signer/roles/linux-admins
vault delete ssh-otp/roles/linux-otp
vault secrets disable ssh-client-signer/
vault secrets disable ssh-otp/
vault policy delete ssh-client-signer-app ssh-otp-app
```

Then press `Ctrl+C` in Terminal 1 to discard the in-memory dev server.

## What just happened (why it is designed this way)

- **The CA private key never leaves Vault.** Hosts only ever receive the public key; the operator only ever receives a signed certificate for a public key they already own. Signing cannot be turned into key exfiltration.
- **Short TTLs instead of revocation lists.** Certificates default to 30m with a 2h ceiling; OTPs live 5m and are single-use. Because SSH artefacts are not renewable leases, keeping TTLs short is the primary containment.
- **Principals and extensions are explicit.** The CA role allows one user and two extensions (`permit-pty`, `permit-port-forwarding`); the OTP role allows one user and one source CIDR. `allowed_users = "*"` is deliberately avoided.
- **Two tokens, two narrow paths.** `ssh-client-signer-app` can only sign for `linux-admins`; `ssh-otp-app` can only request OTPs for `linux-otp`. Neither can edit roles, read the CA configuration or change the mounts.
- **OTP binds identity to network location.** An OTP is only honoured for the username and target IP it was issued for, inside `cidr_list`, and only while its 5m lease is alive — a copied OTP is useless elsewhere and expires quickly.
- **Nothing is shared between the modes.** Two separate mounts, two roles, two policies: you can disable or rotate one mode without touching the other.
