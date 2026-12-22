# Seal Wrap — Vault Enterprise HSM sealing, seal wrapping, and recovery-key rekey

**Vault Enterprise** — requires a valid Vault Enterprise license with the Plus (HSM) tier for PKCS#11 auto-unseal and seal wrapping. Seal wrapping and HSM auto-unseal are not available in Vault Community Edition or in basic Enterprise tiers without HSM support, and nothing in this repository touches a live cluster. Every command is a template from the official Vault Enterprise documentation.

- **Edition / license:** Vault Enterprise Plus (HSMs). An active or trial Plus license is required for seal wrapping and PKCS#11 auto-unseal. Confirm the seal type and features with `vault read sys/seal-status` and `vault read sys/license/status`.
- **Minimum Vault version:** 1.11+ recommended. Recovery-key rekey (`vault operator rekey -target=recovery`, `/sys/rekey-recovery-key/*`) and `sys/sealwrap/rewrap` are documented for current Vault Enterprise releases; check flag names with `vault operator rekey -help` on your binary.
- **HSM requirements:** a PKCS#11 v2.2-or-higher provider library, the GNU libltdl library for your server architecture, and one AES key plus one HMAC key in the HSM (Vault can generate them on first init, or you can create them manually).

## What it is

Vault seals protect the cluster's root key. **Auto-unseal** moves that protection to an external seal (here an HSM through PKCS#11): the root key is stored encrypted by the HSM key, and Vault unseals automatically while the HSM is reachable. **Seal wrapping** adds a second layer of protection above Vault's built-in barrier: selected values ("Critical Security Parameters") are encrypted with the seal's key in addition to the barrier, so reading or writing them requires the HSM.

This topic covers three related operational concerns:

1. **HSM PKCS#11 auto-unseal** — the `seal "pkcs11"` stanza, HSM key labels, and why the HSM must be online at runtime.
2. **Seal wrapping** — enabled by default on supporting seals; always on for core CSPs (recovery key, stored key shares, root key, keyring); opt-in per mount with the mount option `seal_wrap = true` at mount time; inspectable through `sys/mounts` and re-wrapped in bulk with `sys/sealwrap/rewrap`.
3. **Recovery keys and the rekey ceremony** — with HSM/auto-unseal, Vault splits keys differently: the HSM unseals the barrier, and a separate set of **recovery keys** (Shamir shares) authorizes recovery operations such as `generate-root`, DR operation tokens, and rekeying. Rekeying those recovery keys is a human ceremony with optional dual control, verification, and PGP-encrypted backup.

## When to use it / When NOT to use it

**Use seal wrap and HSM auto-unseal when you need:**

- Root key and selected secrets encrypted by an HSM (FIPS 140-2/3 key storage and transport compliance, PCI-DSS, HIPAA, GRC audits).
- Automatic unsealing after restarts so operators do not hold unseal keys for day-to-day recovery.
- An extra layer of protection for high-value mount parameters (LDAP/RADIUS/Okta/AWS auth config, PKI issuer keys, SSH CA keys, KMIP managed objects and CA keys, Transit keys and policy).
- A documented recovery-key rekey ceremony with dual control and verifiable rotation.

**Do NOT use it when:**

- You are on Vault Community Edition, or hold an Enterprise license without HSM/Plus entitlement — seal wrapping and HSM auto-unseal will not work.
- You have no highly available HSM: with seal wrapping the seal must be reachable throughout runtime, and a mount with `seal_wrap` enabled talks to the HSM on every write. An HSM outage becomes a Vault availability incident.
- You need per-namespace or per-tenant key isolation — seal wrapping is cluster-wide and namespaces share the cluster seal.
- You need encryption of every value in every mount: seal wrapping only wraps the CSP fields a plugin marks as wrappable (or all/none if the plugin author chose), and wrapping adds latency.
- You expect seal wrap to replace backups: wrapped entries still replicate and are still deleted by deletes. Keep snapshots and an HSM key backup/escrow plan.
- You want to try this on a `vault server -dev` server: dev mode has no HSM seal. The dev server is an in-memory, local development only environment; it cannot exercise PKCS#11, recovery keys, or seal wrap.

## How it works

```
        Vault Enterprise node                                HSM (PKCS#11 library, e.g. libCryptoki2_64.so)
   +--------------------------------------+            +----------------------------------------------+
   | storage backend (barrier encryption) |            | slot (or token_label)                        |
   |                                      |            |   key_label      -> AES-256 wrapping key     |
   |   +-- seal wrap layer --------------------------------------------> encrypt/decrypt via PKCS#11 |
   |   |     always wrapped:              |   PKCS#11  |   hmac_key_label -> HMAC key                 |
   |   |       recovery key, stored key   |<---------->|   (non-exportable if Vault generated them)   |
   |   |       shares, root key, keyring  |            |                                              |
   |   |     opt-in per mount:            |            +----------------------------------------------+
   |   |       options { seal_wrap = true }|                     ^
   |   +----------------------------------+                     | HSM must be online at runtime:
   |   root key stored encrypted by HSM key                     | every wrapped write hits the HSM
   |   recovery keys (Shamir) held by people                    | values cached unwrapped in memory
   +--------------------------------------+                     | for reads
             |
             v
   sys/seal-status  -> type: pkcs11, recovery_seal: true, sealed: true/false
   sys/mounts       -> per-mount seal_wrap: true/false (read via vault secrets list -detailed)
   sys/sealwrap/rewrap -> GET progress (entries.failed/processed/succeeded, is_running)
                          POST starts a background rewrap (restricted root)
```

Key mechanics:

- **Seal wrapping is on by default with a supporting seal.** Setting `disable_sealwrap = true` in the Vault configuration file disables wrapping for regular storage entries, but it is a **lazy downgrade**: as keys are accessed or written their wrapping status changes, and removing the flag is a lazy upgrade. Auto-unsealing still works and the root key is still protected by the seal — `disable_sealwrap` only stops wrapping other entries.
- **Some values are always wrapped.** With a supporting seal, the recovery key, stored key shares, root key, keyring, and other core CSPs are always seal-wrapped regardless of `disable_sealwrap`.
- **Mounts opt in at creation time.** Mount a backend with the `seal_wrap` option set to `"true"` in `options` (`POST /sys/mounts/:path`). The `options` map takes string values, so the JSON is `"options": {"version": "2", "seal_wrap": "true"}`. This value **cannot be changed later**; changing it means re-mounting and migrating data. The resulting flag is visible as `seal_wrap` in `sys/mounts` and in the `vault secrets list -detailed` output.
- **`sys/seal-status` does not show a seal_wrap field.** It reports the seal `type` (for example `pkcs11`), `initialized`, `sealed`, `recovery_seal: true`, and (on Shamir seals) `n`/`t`/`progress`. To check wrapping, read `sys/mounts` (per-mount `seal_wrap`) and `sys/sealwrap/rewrap`.
- **Bulk rewrap exists for seal changes.** `GET sys/sealwrap/rewrap` returns `entries.failed`, `entries.processed`, `entries.succeeded`, and `is_running`. `POST sys/sealwrap/rewrap` starts a background job that re-wraps all seal-wrapped entries using the current seal; it is a restricted endpoint (root or `sudo` on the exact path) and returns 202 when started (or 200 if already running). Run it after rotating or changing HSM keys, after a seal migration, or after upgrading into seal wrap support.
- **Rotation of the HSM key.** Generate a new HSM key under a new label (Vault or HSM tooling), point `key_label`/`hmac_key_label` at the new labels while keeping `default_key_label`/`default_hmac_key_label` aimed at the previous labels (these default to the primary labels and are used for decryption, so rotating `key_label` without them can break decryption), restart Vault nodes so they load the new configuration, run `sys/sealwrap/rewrap`, watch until `is_running` is false and `entries.failed` is zero, and only then retire the old HSM keys.
- **HSM auto-unseal changes key handling.** The root key is stored encrypted by the HSM key, so during `vault operator init` the key shares, threshold, and stored shares must be set to `1` (`-key-shares=1 -key-threshold=1`); Vault deliberately does not adjust these for you. Recovery keys (a separate Shamir split) authorize recovery operations like `generate-root`, DR operation tokens, and rekeying. Both root key rekey and rotation of the underlying data encryption key are supported with an HSM.
- **The seal is transparent to replication.** Seal wrapping happens below replication; replicating clusters exchange which values should be wrapped, and each cluster's local seal implements it. Each cluster can use distinct HSM keys, and a Shamir-sealed primary can replicate to HSM-sealed secondaries.
- **Performance.** HSM and remote seal operations are often one to two orders of magnitude slower than local crypto. A mount with `seal_wrap` enabled interacts with the HSM on every write; values are cached in memory un-seal-wrapped (still barrier-encrypted) so reads are less affected.

### Recovery-key rekey ceremony (CLI and API)

| Step | CLI (Vault Enterprise) | API |
| :--- | :--- | :--- |
| Start | `vault operator rekey -target=recovery -init -key-shares=5 -key-threshold=3` | `POST /sys/rekey-recovery-key/init` with `secret_shares`, `secret_threshold`, optional `pgp_keys`, `backup`, `require_verification` |
| Check progress | `vault operator rekey -target=recovery -status` | `GET /sys/rekey-recovery-key/init` |
| Submit shares | each holder runs `vault operator rekey -target=recovery -nonce="<NONCE>"` and enters their recovery key | `POST /sys/rekey-recovery-key/update` with `key` and `nonce` |
| Verify (if `-verify`) | `vault operator rekey -target=recovery -verify -nonce="<NONCE>"` with the new shares | `POST`/`GET`/`DELETE /sys/rekey-recovery-key/verify` |
| Backup retrieval | `vault operator rekey -backup-retrieve` / `-backup-delete` | `GET`/`DELETE /sys/rekey/recovery-key-backup` |
| Cancel | `vault operator rekey -target=recovery -cancel` | `DELETE /sys/rekey-recovery-key/init` |

With `-verify`, the rekey is not complete (and the recovery key is not actually rotated) until the new shares are entered into the verification step. All `/sys/rekey-recovery-key/*` endpoints are restricted: root token or `sudo` on the exact paths.

## Prerequisites

- **License:** Vault Enterprise Plus (HSM) entitlement. Verify with `vault read sys/license/status`.
- **HSM:** PKCS#11 v2.2+ integration library for your HSM vendor; GNU libltdl installed for the server architecture; an initialized HSM slot/token; an AES key and an HMAC key, either generated by Vault (`generate_key = true` on first initialization) or created manually with your HSM tooling. If your backup strategy needs exportable keys, create the keys yourself; Vault-generated keys are marked non-exportable.
- **Availability:** HSM must be online and reachable throughout Vault's runtime, with HA for the HSM too. Plan HSM maintenance so it never takes all HSM paths down.
- **Configuration:** `config/vault-pkcs11.hcl` merged into each node's `vault.hcl` with real library path, slot or token label, key labels, and the PIN supplied through the `VAULT_HSM_PIN` environment variable (strongly recommended over the config file).
- **Custody:** recovery keys (and any PGP keys used to encrypt new shares) distributed to separate holders; an out-of-band channel for the nonce; a secure store for backups. Root token generated at init must be stored safely and revoked after provisioning.
- **Change window:** enabling seal wrap or rotating HSM keys is cluster maintenance; expect HSM load during `sys/sealwrap/rewrap`.
- **No live cluster:** every command here is a template. Never run a rekey ceremony or trigger a rewrap casually; verify the cluster and HSM state first.

## Step-by-step walkthrough

Because seal wrap and PKCS#11 auto-unseal require a real HSM and a Vault Enterprise Plus license, the "basic" example is a **ceremony runbook** rather than a dev-server demo. Read [`examples/basic/README.md`](examples/basic/README.md) in order:

1. Confirm license, seal type, and HSM readiness.
2. Mount an example KV v2 mount with the `seal_wrap` option using `config/mount-sealwrap.json` and confirm the `seal_wrap` flag in `vault secrets list -detailed`.
3. Inspect existing seal-wrapped entries and rewrap state with `vault read sys/sealwrap/rewrap`.
4. Run the recovery-key rekey ceremony following `config/rekey-ceremony-checklist.md`: init with `-target=recovery -init -key-shares=5 -key-threshold=3 -verify`, collect shares, verify new shares, retrieve PGP backup if used, cancel if aborted.
5. Rotate the HSM key label and run `vault write -f sys/sealwrap/rewrap`, monitoring `entries.failed` until zero.

Supporting files:

- [`config/vault-pkcs11.hcl`](config/vault-pkcs11.hcl) — server configuration with `seal "pkcs11"`, raft storage, TLS listener, `api_addr`/`cluster_addr`, and comments on `disable_sealwrap`.
- [`config/mount-sealwrap.json`](config/mount-sealwrap.json) — API payload for `POST /sys/mounts/kv-sealed` with `options.seal_wrap = "true"` and explicit TTLs.
- [`config/rekey-ceremony-checklist.md`](config/rekey-ceremony-checklist.md) — dual-control ceremony checklist for rotating recovery keys.
- [`policies/seal-wrap-operator.hcl`](policies/seal-wrap-operator.hcl) — least-privilege operator policy for seal status, mount creation with seal wrap, and `sys/sealwrap/rewrap`, with `sudo` only on restricted paths.
- [`policies/rekey-operator.hcl`](policies/rekey-operator.hcl) — least-privilege operator policy for the recovery-key rekey endpoints, with `sudo` only on restricted paths.

## Verification

Run [`verify.sh`](verify.sh). It is read-only and never triggers a rewrap or rekey:

- `vault status -format=json` and `vault read sys/seal-status` for seal `type`, `initialized`, `sealed`, `recovery_seal`, `n`/`t`;
- `vault secrets list -detailed` filtered to show mount paths and `seal_wrap` values (no secret data);
- `vault read -format=json sys/sealwrap/rewrap` for `is_running` and `entries.failed`/`processed`/`succeeded` (if the token lacks `sudo` the read is reported as skipped, not failed);
- license feature/plan hints where visible, and capability probes for the operator paths.

It never reads or prints recovery keys, unseal keys, HSM PINs, root tokens, or secret values.

## Rotation and revocation

See [`rotate-revoke.md`](rotate-revoke.md). Summary:

- **Rotate recovery keys** with the rekey ceremony (`vault operator rekey -target=recovery -init ...`), ideally with `-verify` and PGP-encrypted backup. Cancel an abandoned attempt with `vault operator rekey -target=recovery -cancel` and delete the backup with `vault operator rekey -backup-delete`.
- **Rotate the HSM key** by generating new HSM keys, updating `key_label`/`hmac_key_label` with `default_key_label`/`default_hmac_key_label` protecting decryption, restarting nodes, and running `vault write -f sys/sealwrap/rewrap` until clean.
- **Revoke compromised material:** rotate the root token, rotate recovery keys, revoke leases (`vault lease revoke -prefix ...`), and revoke tokens by accessor; for a compromised HSM key, rotate and rewrap, then disable the old key in the HSM.
- **Remove wrapped mounts carefully:** `seal_wrap` cannot be turned off on an existing mount; export/migrate data and re-mount without it (or disable the mount with `vault secrets disable <path>/`).
- **Seal migration** (for example Shamir to HSM auto-unseal) is a separate, version-sensitive procedure; follow the official seal migration guidance for your Vault version. This repository does not automate it.

## Troubleshooting

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| `vault secrets list -detailed` shows `seal_wrap: false` for a mount you expected to be wrapped | The mount was created without `"seal_wrap": "true"` in `options`; the option cannot be changed after mount | Migrate the data and re-mount using `config/mount-sealwrap.json` (or the API) with `"options": {"seal_wrap": "true"}` |
| `vault read sys/seal-status` has no seal_wrap field | `sys/seal-status` reports the seal `type` and `recovery_seal`, not mount wrapping | Check `sys/mounts` / `vault secrets list -detailed` for per-mount `seal_wrap`, and `sys/sealwrap/rewrap` for wrap state and progress |
| Vault fails to start with a `seal "pkcs11"` error | Wrong `lib` path, missing GNU libltdl, wrong `slot`/`token_label`, wrong PIN, or missing HSM key labels | Verify the library loads with your HSM vendor tools, set `pin` via `VAULT_HSM_PIN`, confirm slot and labels; check Vault startup logs (never log the PIN) |
| HSM timeouts or Vault writes become slow | Seal wrap interacts with the HSM on every wrapped write; HSM is overloaded, offline, or not HA | Restore HSM availability/HA, size `max_parallel` for your HSM, and remember reads are cached in memory unwrapped but writes still hit the HSM |
| `POST sys/sealwrap/rewrap` returns `permission denied` | The endpoint is a restricted root endpoint | Use the root token or a token bound to `policies/seal-wrap-operator.hcl` with `sudo` on `sys/sealwrap/rewrap` |
| Rewrap finishes with `entries.failed` greater than zero | Some entries could not be decrypted/re-wrapped, often after changing HSM key labels without keeping the old decryption label | Restore `default_key_label`/`default_hmac_key_label` to the previous labels (or the correct keys in the HSM), restart, and re-run `vault write -f sys/sealwrap/rewrap` |
| `vault operator rekey -target=recovery -init` errors with recovery target not supported | The cluster is sealed with Shamir (no recovery keys) or the seal does not support recovery keys | Use the barrier-target rekey flow (`vault operator rekey -init ...`) for Shamir seals; `-target=recovery` only applies to seals that support recovery keys (HSM/auto-unseal) |
| Rekey appears stuck or a share was entered by the wrong holder | An attempt is in progress, waiting for a threshold of recovery shares | Check `vault operator rekey -target=recovery -status`; cancel with `vault operator rekey -target=recovery -cancel` and restart with a fresh nonce; only one attempt can run at a time |
| Verification step fails after collecting shares with `-verify` | The new shares were transcribed incorrectly during verification, or verification was never completed | Cancel and restart the ceremony; with `-verify` the recovery key is not rotated until the new shares pass verification (`-verify -nonce="<NONCE>"`) |
| Backup retrieval returns nothing | `-backup` requires PGP keys, and backups are cleared on success or cancel | Ensure `-pgp-keys` and `-backup` were supplied at init; retrieve before the ceremony succeeds if you need the encrypted backup |
| `vault operator init` with PKCS#11 rejects key share settings | With an HSM, Vault requires key shares, threshold, and stored shares to be `1` | Initialize with `-key-shares=1 -key-threshold=1`; recovery keys are issued separately for recovery operations |
| `disable_sealwrap = true` did not immediately un-wrap everything | It is a lazy downgrade; entries are re-wrapped/un-wrapped as they are accessed | Expect a gradual transition; auto-unseal and root key protection are unaffected; remove the flag to lazily upgrade again |

## Security notes

- **HSM availability is Vault availability.** Seal wrap requires the seal at runtime. With `seal_wrap` mounts, every write reaches the HSM. Build HSM redundancy and monitor it like Vault itself.
- **Recovery keys are not unseal keys.** With HSM auto-unseal the HSM unseals the barrier; recovery keys authorize `generate-root`, DR operation tokens, and rekeying. Split them across separate holders (for example 5 shares, threshold 3) and never store a quorum together.
- **Protect the ceremony.** Share the nonce out of band, keep the OTP or PGP private keys with the initiator, use `-verify` so a mistyped share cannot silently rotate keys, and use `-pgp-keys` plus `-backup` for encrypted backups that are deleted after success. Run the ceremony in a controlled room with an observer and record who submitted each share (never the share itself).
- **Non-exportable HSM keys cut both ways.** Vault-generated HSM keys are non-exportable, which protects them but means your disaster plan must rely on HSM backup/replication and key escrow procedures. If your HSM backup strategy requires exportable keys, generate the AES and HMAC keys yourself with the right attributes.
- **PIN handling.** Supply the PKCS#11 PIN through `VAULT_HSM_PIN` in the service environment, never in a committed config file, shell history, or process arguments.
- **Restricted endpoints need `sudo`.** `sys/sealwrap/rewrap` and all `/sys/rekey-recovery-key/*` endpoints are restricted. Grant `sudo` only on exact paths to break-glass operators; use `policies/seal-wrap-operator.hcl` and `policies/rekey-operator.hcl` as templates.
- **`disable_sealwrap` is a lazy downgrade.** It does not disable auto-unseal or remove root key protection, but it reduces protection for other entries over time and can be reversed by removing the flag. Treat changing it as a security-relevant change and rewrap afterwards.
- **Wrapper does not replace backups.** Seal wrap protects data at rest; deletes and corruption still propagate. Keep snapshots and test restores, and remember replication conveys wrap instructions but each cluster implements them with its own local seal keys.
- **Know the wrapped parameters.** Auth method configs (LDAP, RADIUS, Okta, AWS), PKI issuer keys, SSH CA keys, KMIP managed objects and CA keys, and Transit keys and policy are common seal-wrapped values. Plan HSM capacity for the mounts you opt in.

## Related

- [DR replication](../dr-replication/README.md) — recovery keys authorize DR operation tokens; seal wrapping is transparent to replication.
- [Performance replication](../performance-replication/README.md) — each cluster's own HSM key can implement seal wrapping.
- [Namespaces](../namespaces/README.md) — namespaces share the cluster seal; seal wrap is not per-tenant.
- [Transform](../../../secrets/enterprise/transform/README.md) and [KMIP](../../../secrets/enterprise/kmip/README.md) — KMIP managed objects and CA keys are seal-wrapped.
- [Seal wrap example](examples/basic/README.md)
- [Verification script](verify.sh)
- [Rotation and revocation](rotate-revoke.md)
- [Vault core basics](../../../vault-core/README.md)
