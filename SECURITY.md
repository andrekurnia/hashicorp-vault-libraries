# Security policy

## Scope

`vault-libraries` is a **static documentation and template repository**. It contains no running
service, no deploy-time code and no credentials. The only server it ever teaches you to start is
a throwaway in-memory `vault server -dev` for local development.

Because people copy these templates into real environments, security reports are welcome for:

- a file that contains or resembles a real secret, token, unseal share, recovery key or private key;
- an example policy that is broader than the walkthrough needs (missing `deny`, wildcard
  capability, unexplained `sudo`, missing comments);
- a mount or role example that omits explicit lease or token TTLs;
- a `verify.sh` that prints secret values or mutates Vault state;
- a command, endpoint or config that is wrong, unsafe or misleading when copied as-is;
- a defect in `tools/` (for example, a validator or scanner rule that can be bypassed);
- CI workflow permissions or pinning problems in `.github/workflows/validate.yml`.

## Reporting a vulnerability

Do **not** open a public issue for anything that could contain or hint at a real secret or an
exploitable misconfiguration. Use GitHub's private vulnerability reporting: open the repository's
**Security** tab and choose **Report a vulnerability**. The report stays private until it is
addressed.

Please include:

- the file path and line (or folder) affected;
- why it is a problem and the impact if someone copies it as-is;
- for leaked-credential reports, redact the value — never paste real secret values into the report.

This is a personal, best-effort open-source project: reports are acknowledged as soon as
practical, usually within a few days. There is no bug bounty.

## What happens next

- The report is confirmed and scoped (documentation-only issue versus something that could be
  copied into a real deployment).
- The affected content is fixed or removed, and a static validator rule is added when the class
  of problem is detectable automatically.
- Reporters are credited in [CHANGELOG.md](CHANGELOG.md) unless they prefer not to be named.

## Guarantees for contributors and users

- No file in this repository contains a real token, unseal share, recovery key, private key block
  or secret value. Every push and pull request runs `node tools/secret-scan.mjs` and
  `node tools/validate.mjs` in CI.
- Commands and configurations are templates for clusters *you* control. See
  "Verification and caveats" in [README.md](README.md) for what is and is not exercised.
- CI workflows request only `contents: read` and use a throwaway dev-only root token against an
  in-memory dev server for the smoke test.
