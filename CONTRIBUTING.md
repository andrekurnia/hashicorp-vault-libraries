# Contributing to vault-libraries

Thanks for helping improve this template library. Contributions follow the same rules every
existing folder already follows, and the static validator enforces most of them.

## Ground rules

1. **Placeholders only.** No real tokens, unseal keys, recovery keys, root tokens, private keys,
   passwords, snapshots or `.env` files. Use `<ROOT_TOKEN>`, `<UNSEAL_KEY>`, `<DB_PASSWORD>`,
   `$VAULT_TOKEN`, `changeme`.
2. **Static templates, no live infrastructure.** Nothing in the repository may call a real Vault
   cluster, cloud API or HSM. The only server mentioned as runnable is a throwaway in-memory
   `vault server -dev`, clearly labelled local development only.
3. **Least privilege.** Policies grant only the capabilities a path needs: no `"*"` capability,
   one trailing `/*` wildcard at most, a comment directly above every path block, and `deny` or
   `sudo` only with an explaining comment directly above the block (mentioning `sudo`).
4. **Short-lived by default.** Every mount example sets `default_lease_ttl` and `max_lease_ttl`;
   every role sets `token_ttl` and `token_max_ttl`.
5. **OSS vs Enterprise.** Enterprise-only material lives under an `enterprise/` folder and is
   labelled **Vault Enterprise** near the top of its README and in the comments of the HCL that
   uses it. OSS folders never depend on Enterprise features.
6. **Read-only verification.** `verify.sh` checks status, metadata, TTLs and capabilities only —
   never secret values — never mutates Vault state, and prints
   `SKIPPED: vault CLI not installed` when the CLI is missing.
7. **Relative links only.** No external images, badges or links in Markdown.
8. **No task markers.** Never leave inline task markers in files; open an issue instead.

## Repository layout

Every topic folder has the same shape:

```
<topic>/
  README.md              # What it is > When to use it (and when not) > How it works >
                         # Prerequisites > Step-by-step walkthrough > Verification >
                         # Rotation and revocation > Troubleshooting > Security notes > Related
  policies/*.hcl         # least-privilege, commented, start with a # header comment
  config/                # vault.hcl snippets, JSON payloads, YAML, units, scripts
  examples/basic/README.md
  verify.sh              # read-only checks (never prints secret values)
  rotate-revoke.md       # numbered rotate / revoke / teardown steps
```

Top-level areas: `vault-core/`, `auth/`, `secrets/`, `integrations/`, `operations/`,
`use-cases/` (tiered playbooks: `common/`, `mid/`, `heavy/`, `heavy/enterprise/`), `docs/`
(decision matrix and cheat sheet), `tools/` (Node scripts) and `.github/` (CI and templates).

## Adding or changing a topic

1. Copy the structure of an existing topic folder, for example
   [`secrets/kv/`](secrets/kv/README.md) or [`auth/approle/`](auth/approle/README.md).
2. Keep the README section order above. `vault-core/` is the only topic with its own layout.
3. Put every mount/role example in `examples/basic/README.md` with explicit TTLs, and make the
   steps copy-paste-safe on a fresh `vault server -dev` (which pre-mounts KV v2 at `secret/` —
   use `vault secrets enable ... kv || vault secrets tune ... secret/`).
4. If the topic uses an Enterprise-only feature, create it under an `enterprise/` folder and
   add the **Vault Enterprise** label to the README and to the affected HCL comments.
5. Add the topic to the folder map and documentation index in the root [README.md](README.md)
   and to the counts table if the totals change.

## Adding a use-case playbook

- Common (`use-cases/common/C1.x-*.md`), Mid (`use-cases/mid/M1.x-*.md`) or Heavy
  (`use-cases/heavy/H1.x-*.md`; Enterprise playbooks under `use-cases/heavy/enterprise/`).
- Keep the metadata block (`**Tier:**`, `Topic folder`, ...) and the 9-section order:
  Goal > Architecture > Prerequisites > Policies > Steps > Verify > Rotate / Revoke / Destroy >
  Read it > Pitfalls & production hardening.
- Enterprise playbooks must contain the words **Vault Enterprise** and live only under
  `heavy/enterprise/`. Register the new playbook in [use-cases/README.md](use-cases/README.md).

## Checks to run before opening a pull request

Node.js 20+ is enough for the three repository scripts (no `npm install`):

```bash
node tools/validate.mjs     # structure, sections, policy HCL, verify.sh, secrets, Enterprise labels
node tools/check-links.mjs  # every relative Markdown link must resolve
node tools/secret-scan.mjs  # broader secret-shaped literal and credential-file scan
```

If the tools are installed, also run:

```bash
shellcheck --severity=warning $(find . -name '*.sh' -not -path './.git/*')   # every verify.sh and helper
vault policy fmt <copy-of-policy.hcl>                                        # compare against the committed file
```

CI runs all of the above against a pinned Vault CLI, and also runs the `vault-core` walkthrough
plus its `verify.sh` against a throwaway in-memory `vault server -dev`. For local checks you can
reproduce that with your own dev server — see
[`vault-core/examples/basic/README.md`](vault-core/examples/basic/README.md).

## Pull requests

- One logical change per pull request; keep the diff easy to review.
- Fill in the pull request template checklist.
- Describe *why* the change is needed and which topic folder or use case it affects.
- Maintainers may ask for a matching validator rule when a new class of mistake is involved.

## Reporting security problems

Do not open a public issue for anything that could contain or hint at a real secret, token or
key. Follow [SECURITY.md](SECURITY.md) instead.
