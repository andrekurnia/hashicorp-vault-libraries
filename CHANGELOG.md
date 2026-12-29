# Changelog

All notable changes to this repository are recorded here. Releases are tagged on `main` as
`vMAJOR.MINOR.PATCH` and follow semantic versioning for the template pack.

## [1.1.0] - 2026-12-29

### Added

- **12 new use-case playbooks** (47 → 59), all following the 9-section layout:
  - **Common** (16 → 20): `C1.17` SSH signed user certificates from a host CA, `C1.18` TLS
    certificate auth for a service over mTLS, `C1.19` identity entities, internal groups and
    aliases for shared policies, `C1.20` envelope encryption with Transit datakey.
  - **Mid** (17 → 20): `M1.18` LDAP login with group-based policy mapping, `M1.19` Active
    Directory service accounts with check-out/check-in libraries, `M1.20` unseal key rekey and
    root token rotation with verification.
  - **Heavy OSS** (9 → 12): `H1.15` seal migration from Shamir unseal keys to cloud KMS
    auto-unseal, `H1.16` Vault HA on Consul storage (ACLs, service registration, snapshots),
    `H1.17` storage migration from the `file` backend to integrated storage (Raft) with
    `vault operator migrate`.
  - **Vault Enterprise** (5 → 7): `H1.18` format-preserving encryption and tokenization for PCI
    cardholder data, `H1.19` key management interoperability service for database TDE.
- `tools/validate.mjs` now enforces use-case index consistency: every playbook must be listed in
  `use-cases/README.md` and the tier-table playbook counts must match the folders.

### Changed

- Counts and indexes updated in [README.md](README.md) and
  [use-cases/README.md](use-cases/README.md): 59 use cases (Common 20, Mid 20, Heavy 19 — of
  which 7 Vault Enterprise).

## [1.0.1] - 2026-12-28

### Fixed

- CI: the pinned Vault CLI is now downloaded under its release archive name
  (`vault_<version>_linux_amd64.zip`) so `sha256sum -c` against the published checksum file
  finds it. This fixes the `vault-policy-fmt` and `dev-smoke` jobs in the v1.0.0 workflow file;
  repository content is otherwise identical to v1.0.0.

## [1.0.0] - 2026-12-28

First public release.

### Added

- **51 topic folders**: `vault-core/` (1), `auth/` (12), `secrets/` (13, of which 2 Enterprise
  under `secrets/enterprise/`), `integrations/` (9) and `operations/` (16, of which 5 Enterprise
  under `operations/enterprise/`).
- **96 least-privilege policy files** with header comments, a comment above every path block,
  no wildcard capabilities and explicit `sudo`/`deny` justifications.
- **51 `examples/basic/` walkthroughs** with explicit lease and token TTLs.
- **47 use-case playbooks** in `use-cases/`: Common (16), Mid (17) and Heavy (14 — 9 OSS plus 5
  **Vault Enterprise** under `heavy/enterprise/`), each with the same 9-section layout.
- **Per-topic `verify.sh` and `rotate-revoke.md`**: read-only verification scripts (never print
  secret values) and numbered rotate / revoke / teardown checklists.
- **Tooling** in `tools/`: dependency-free Node.js scripts — `validate.mjs` (structure, policy
  HCL, documentation sections, `verify.sh` guarantees, secret-shaped literals, Enterprise keyword
  placement), `check-links.mjs` (relative Markdown links) and `secret-scan.mjs` (broader
  secret-shaped literal and credential-file scan).
- **CI** (`.github/workflows/validate.yml`): the three Node checks, ShellCheck on every shell
  script, `vault policy fmt` against a pinned Vault CLI, and a smoke test of the `vault-core`
  walkthrough plus its `verify.sh` against a throwaway in-memory `vault server -dev`.
- **Docs**: [`docs/decision-matrix.md`](docs/decision-matrix.md) (auth method chooser, secrets
  engine chooser, OSS-versus-Enterprise feature table, delivery path table) and
  [`docs/cheatsheet.md`](docs/cheatsheet.md) (one-page CLI cheat sheet).
- **Repository hygiene**: [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), issue
  templates, a pull request template, `CODEOWNERS`, `.gitignore` and the MIT [LICENSE](LICENSE).

### Fixed

- KV v2 mount steps across walkthroughs, READMEs and playbooks are now idempotent:
  `vault secrets enable ... kv || vault secrets tune ... secret/`. They succeed both on a fresh
  cluster and on a fresh `vault server -dev`, which pre-mounts KV v2 at `secret/` (previously
  the enable step failed with `path is already in use`).

### Changed

- `tools/validate.mjs` now also enforces topic README section order (except `vault-core`), the
  **Vault Enterprise** label at the top of Enterprise topic READMEs, lease TTL mentions in
  walkthroughs, use-case section order and metadata, policy header comments, `verify.sh`
  boilerplate and read-only behaviour, and `rotate-revoke.md` structure.
- CI no longer skips `vault policy fmt`: it installs a pinned Vault CLI and verifies its
  checksum; ShellCheck and the dev-server smoke test are now part of every push and pull request.
