## Summary

<!-- What does this change and why? Link the affected topic folder or use case. -->

## Type of change

- [ ] New topic folder or example
- [ ] New use-case playbook
- [ ] Fix to an existing command, policy or doc
- [ ] Tooling or CI change

## Checklist

- [ ] `node tools/validate.mjs` passes locally (0 failures, 0 warnings)
- [ ] `node tools/check-links.mjs` passes locally
- [ ] `node tools/secret-scan.mjs` passes locally
- [ ] No real tokens, unseal/recovery keys, root tokens, private keys, passwords or snapshots — placeholders only
- [ ] Policies are least privilege (no `"*"` capability, `sudo` and `deny` explained by a comment directly above the block, one trailing `/*` at most)
- [ ] Every mount and role example sets explicit default/max lease or token TTLs
- [ ] `verify.sh` stays read-only, never prints secret values and keeps the `SKIPPED` line for a missing CLI
- [ ] Enterprise-only material lives under an `enterprise/` folder and is labelled **Vault Enterprise**
- [ ] Markdown uses relative links only; counts in the root README are updated if topics, policies, examples or use cases changed
