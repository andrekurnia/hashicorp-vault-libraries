# SSH secrets engine — short-lived SSH access with signed certificates or one-time passwords

**Edition:** Vault OSS · **Minimum Vault version:** 1.15+ (the `ssh` secrets engine is bundled with Vault; the `/ssh/issue/:name` endpoint mentioned below requires Vault 1.12+ and is not used by this walkthrough)

## What it is

The `ssh` secrets engine removes long-lived SSH keys and shared passwords from the login path. Vault holds an SSH certificate authority (CA) key pair and/or issues single-use one-time passwords (OTPs), and every login is tied to a short TTL and a Vault policy. The engine runs in two distinct modes, and you choose per mount:

| Mode | Role `key_type` | How a user logs in | What the target host needs |
| --- | --- | --- | --- |
| **Signed SSH certificates** (recommended) | `ca` | User keeps their own key pair; Vault signs the public key into a short-lived certificate. `sshd` trusts the CA public key and accepts the certificate for the listed principals. | `TrustedUserCAKeys /etc/ssh/trusted-user-ca-keys.pem` in `sshd` config |
| **One-time passwords (OTP)** | `otp` | User requests an OTP bound to a username and target IP, then uses it as the SSH password. The host verifies it with `vault-ssh-helper` through PAM. | OpenSSH server with `UsePAM yes`, `vault-ssh-helper` installed and its PAM module configured |

A third endpoint, `POST /ssh/issue/:name` (Vault 1.12+), has Vault generate a key pair *and* sign it, returning a private key in the response. This folder does not use it: letting the user keep their own private key avoids putting key material in Vault responses.

## When to use it / When NOT to use it

**Use it when**

- Humans or automation need SSH access to Linux hosts without distributing static `authorized_keys` entries. CA mode is the default choice: no agent on the host, just one trusted public key and a short certificate TTL.
- You need a single revocation lever for SSH access: stop issuing certificates/OTPs from the role, shorten TTLs, and rotate the CA.
- Hosts cannot adopt a CA yet, or you specifically want per-login challenge-response; OTP mode works with an unmodified OpenSSH server plus the `vault-ssh-helper` PAM module.

**Do not use it when**

- You need Windows RDP, database access or anything that is not SSH — this engine speaks only the SSH protocol.
- Target hosts cannot reach the Vault server at login time. In OTP mode `vault-ssh-helper` calls Vault on every login; if hosts are offline from Vault, OTP mode stops working.
- You want long-lived certificates or keys that outlive their TTL; short certificates are the point.
- You are looking for host-to-host application authentication — use a purpose-built auth method and secrets engine instead.

## How it works

**CA mode (mount `ssh-client-signer`, role `linux-admins`):**

```
 operator ──► vault write ssh-client-signer/sign/linux-admins public_key=@id_ed25519.pub valid_principals=<LINUX_USER> ttl=10m
                 │  policy ssh-client-signer-app: create+update on that sign path
                 ▼
           Vault signs the public key with the CA key (never leaves Vault) ──► signed certificate (30m TTL, max 2h)
                 │
 operator ──► ssh -i id_ed25519 -i id_ed25519-cert.pub <LINUX_USER>@<TARGET_HOST>
                 ▼
           host sshd checks the certificate signature against /etc/ssh/trusted-user-ca-keys.pem
           and the principal against the requested user name
```

**OTP mode (mount `ssh-otp`, role `linux-otp`):**

```
 operator ──► vault write ssh-otp/creds/linux-otp ip=<TARGET_IP> username=<LINUX_USER>
                 │  policy ssh-otp-app: create+update on that creds path
                 ▼
           Vault stores a single-use OTP bound to (role, user, ip) with a 5m lease ──► operator receives the OTP
                 │
 operator ──► ssh <LINUX_USER>@<TARGET_IP>   (password prompt)
                 ▼
           host PAM (pam_exec) calls: vault-ssh-helper -config=/etc/vault-ssh-helper.d/config.hcl
           vault-ssh-helper submits the OTP to Vault for verification ──► login allowed / denied
```

Key points:

- The CA private key never leaves Vault. Hosts only ever need the **public** key (`vault read -field=public_key ssh-client-signer/config/ca`).
- Role TTLs govern the artefacts: certificate TTL in CA mode (30m default, 2h max in the sample role), OTP lease TTL in OTP mode (5m, 15m max). SSH leases are not renewable; request a fresh certificate or OTP instead.
- Policies: signing needs **both** `create` and `update` on `ssh-client-signer/sign/<role>`; issuing an OTP needs `create` and `update` on `ssh-otp/creds/<role>`. Role and CA configuration stay operator-only.

## Prerequisites

- Vault OSS 1.15+; `vault` CLI on `PATH`; `jq` optional.
- `ssh-keygen` (OpenSSH client) for the CA-mode signing step; it ships with Git for Windows, macOS and Linux.
- A throwaway `vault server -dev` instance is enough for the **entire** local walkthrough: generating the CA key pair, writing both roles, signing a throwaway demo public key and issuing an OTP all happen inside Vault with no host and no network.
- To actually log in to a host you additionally need:
  - CA mode: an OpenSSH server (8.0+ recommended) with `TrustedUserCAKeys /etc/ssh/trusted-user-ca-keys.pem` and `sshd -t` passing; the CA public key copied to that file.
  - OTP mode: an OpenSSH server with `UsePAM yes`, the `vault-ssh-helper` binary, the PAM stack in `config/pam.d-sshd-otp.conf`, the helper config in `config/vault-ssh-helper.hcl`, and HTTPS reachability from the host to Vault.
- The host-side files in `config/` are reference snippets. They are never applied by this repository and must be reviewed before use on any host.

## Step-by-step walkthrough

Full copy-paste steps are in [`examples/basic/README.md`](examples/basic/README.md). In summary, from the repository root:

```bash
# 1. Application policies (sign for CA mode, creds for OTP mode)
vault policy write ssh-client-signer-app secrets/ssh/policies/ssh-client-signer-app.hcl
vault policy write ssh-otp-app secrets/ssh/policies/ssh-otp-app.hcl

# 2. Enable two ssh mounts with explicit TTL bounds
vault secrets enable -path=ssh-client-signer -default-lease-ttl=10m -max-lease-ttl=24h ssh
vault secrets enable -path=ssh-otp -default-lease-ttl=5m -max-lease-ttl=15m ssh

# 3. CA mode: generate the CA, write the role, sign a throwaway demo key
vault write ssh-client-signer/config/ca generate_signing_key=true
vault read -field=public_key ssh-client-signer/config/ca > /tmp/trusted-user-ca-keys.pem
vault write ssh-client-signer/roles/linux-admins @secrets/ssh/config/role-linux-admins.json

# 4. OTP mode: write the role and request an OTP for a target IP
vault write ssh-otp/roles/linux-otp @secrets/ssh/config/role-linux-otp.json
```

Files used:

- [`policies/ssh-client-signer-app.hcl`](policies/ssh-client-signer-app.hcl) — `create` + `update` on `ssh-client-signer/sign/linux-admins`.
- [`policies/ssh-otp-app.hcl`](policies/ssh-otp-app.hcl) — `create` + `update` on `ssh-otp/creds/linux-otp`.
- [`config/role-linux-admins.json`](config/role-linux-admins.json) — CA-mode role payload (`key_type` `ca`, `allow_user_certificates`, explicit `allowed_users`, `ttl` 30m, `max_ttl` 2h).
- [`config/role-linux-otp.json`](config/role-linux-otp.json) — OTP-mode role payload (`key_type` `otp`, `cidr_list`, `ttl` 5m, `max_ttl` 15m).
- [`config/sshd_config-ca.conf`](config/sshd_config-ca.conf) — `TrustedUserCAKeys` snippet for hosts.
- [`config/sshd_config-otp.conf`](config/sshd_config-otp.conf), [`config/pam.d-sshd-otp.conf`](config/pam.d-sshd-otp.conf), [`config/vault-ssh-helper.hcl`](config/vault-ssh-helper.hcl) — OTP host-side snippets for `sshd`, PAM and `vault-ssh-helper`.

## Verification

[`verify.sh`](verify.sh) is read-only: it checks the mounts, policies, role configuration (no secrets) and the CA public key prefix (public material only). It never reads `ssh-otp/creds/*`, never signs, and never prints private keys, OTPs or certificates:

```bash
export VAULT_ADDR="http://127.0.0.1:8200"
export VAULT_TOKEN="<ROOT_TOKEN>"
bash secrets/ssh/verify.sh
```

Expected output shape:

```
== SSH secrets engine mounts ==
[OK] ssh-client-signer/ mount present
[OK] ssh-otp/ mount present
Path                 Type   Accessor   Default TTL   Max TTL   ...
ssh-client-signer/   ssh    ssh_xxxx   10m           24h       ...
ssh-otp/             ssh    ssh_xxxx   5m            15m       ...
== CA-mode role (linux-admins) ==
  "allow_user_certificates": true,
  "key_type": "ca",
  "max_ttl": "2h",
  "ttl": "30m",
== OTP-mode role (linux-otp) ==
  "cidr_list": "<TARGET_CIDR>",
  "default_user": "<LINUX_USER>",
  "key_type": "otp",
  "port": 22
== CA public key (public material only) ==
  ssh-rsa AAAA...
== Capability probes for current token ==
  ssh-client-signer/sign/linux-admins  -> ...
  ssh-otp/creds/linux-otp              -> ...
All ssh checks completed.
```

## Rotation and revocation

- **Rotate the CA key pair:** re-run `vault write ssh-client-signer/config/ca generate_signing_key=true` to generate a new key pair, then redistribute the new public key to `/etc/ssh/trusted-user-ca-keys.pem` on every host. The moment the old public key is removed from a host, every certificate it signed stops being accepted there.
- **Revoke certificates:** signed certificates are not Vault leases and cannot be individually revoked. Keep TTLs short (30m), stop issuing via the role/policy, and rotate the CA for immediate invalidation.
- **Revoke OTP leases:** `vault lease revoke -prefix ssh-otp/creds/linux-otp` invalidates issued but unused OTPs.
- **Rotate role restrictions:** re-write `config/role-linux-admins.json` / `config/role-linux-otp.json` with tighter `allowed_users`, `allowed_extensions`, `cidr_list` or TTLs, then revoke outstanding leases.
- **Remove resources:** `vault delete ssh-client-signer/roles/linux-admins`, `vault delete ssh-otp/roles/linux-otp`, `vault secrets disable ssh-client-signer/`, `vault secrets disable ssh-otp/`, `vault policy delete ssh-client-signer-app ssh-otp-app`, and remove the temporary demo key files.

All destructive commands with expected results are in [`rotate-revoke.md`](rotate-revoke.md).

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Permission denied (publickey)` although the certificate was signed | `sshd` does not trust the CA, the certificate names a different principal, or `ssh` did not present the certificate | Check `TrustedUserCAKeys` points at the CA public key, inspect `ssh-keygen -Lf <cert>` for the principal, and name the cert `<private-key>-cert.pub` next to the private key |
| `ssh` ignores the certificate | Certificate file name does not match the private key base name | Save as `~/.ssh/id_ed25519-cert.pub` (or pass `-i key -i key-cert.pub`) |
| `403` / permission denied calling `ssh-client-signer/sign/<role>` | Policy missing `create` or `update` | Signing needs both capabilities on the exact sign path |
| Role write rejected: `algorithm_signer` invalid | Role sets `algorithm_signer` incompatible with the CA key type (for example an ed25519 CA with `rsa-sha2-256`) | Keep the default RSA CA for the sample role, or omit `algorithm_signer` when using an ed25519 CA |
| Host rejects a valid certificate on OpenSSH 8.2+ | Legacy `ssh-rsa` SHA-1 signature algorithm | Use the default `rsa-sha2-256` signer; only if a legacy CA is unavoidable add `CASignatureAlgorithms ^ssh-rsa` to the host's `sshd` config |
| OTP login always fails with "Permission denied" | `vault-ssh-helper` not installed, PAM not wired in, or `UsePAM`/challenge-response disabled | Run `vault-ssh-helper -verify-only -config=/etc/vault-ssh-helper.d/config.hcl` on the host and review `config/pam.d-sshd-otp.conf` and `config/sshd_config-otp.conf` |
| OTP issued but login rejected as invalid or expired | OTP TTL (5m) elapsed, OTP already used, or target IP is outside `cidr_list` | Request a new OTP for the exact target IP within the TTL; check the role's `cidr_list` |
| `vault write ssh-otp/creds/<role>` fails with address not allowed | Requested `ip` is not covered by the role's `cidr_list` | Request an IP inside `cidr_list` or update the role payload |
| `vault read ssh-client-signer/config/ca` returns nothing | CA was never generated on this mount | Run `vault write ssh-client-signer/config/ca generate_signing_key=true` |

## Security notes

- **Short certificates beat revocation.** The CA-mode role issues 30m certificates with a 2h maximum; OTPs live 5m and are single-use. Because certificates are not leases, TTL is the primary control — keep it small and rotate the CA if you need to cut everyone off.
- **Explicit principals and extensions.** The sample CA role lists an explicit user in `allowed_users` and only `permit-pty,permit-port-forwarding`. Avoid `allowed_users = "*"`; never enable options you do not need (agent forwarding, user rc, source-address bypass).
- **Explicit source network for OTPs.** `cidr_list` restricts which target IPs an OTP can be issued for. Keep it to the host's management network.
- **Two policies, two jobs.** `ssh-client-signer-app` can only sign for `linux-admins`; `ssh-otp-app` can only request OTPs for `linux-otp`. Neither can read role configuration, alter the CA, or read the CA private key (which never leaves Vault anyway).
- **Do not use `/ssh/issue` casually.** It returns a private key in the API response; the sign flow keeps private keys with the user.
- **Host-side files are privileged.** `pam.d/sshd`, `sshd_config` and `vault-ssh-helper.hcl` change how a host authenticates every login. Apply them with configuration management, keep them root-owned, and keep `tls_skip_verify = false`.
- **The helper config snippet deliberately omits Enterprise-only keys.** The minimal keys shown are the ones a plain OSS helper needs.

## Related

- [`../totp/README.md`](../totp/README.md) — another short-lived, single-use credential flow.
- [`../identity/README.md`](../identity/README.md) — map SSH admins' Vault tokens to entities and groups so policies follow the person.
- [`../../auth/userpass/README.md`](../../auth/userpass/README.md) — a common login method for operators who then request SSH certificates.
- [`../../use-cases/common/C1.9-ssh-otp-host-login.md`](../../use-cases/common/C1.9-ssh-otp-host-login.md) — end-to-end OTP host login use case.
- [`../../vault-core/README.md`](../../vault-core/README.md) — policies, tokens and leases.
- [`../../operations/hardening/README.md`](../../operations/hardening/README.md) — host and cluster hardening checklist.
