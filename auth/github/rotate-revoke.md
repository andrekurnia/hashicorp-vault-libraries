# auth/github — rotation, revocation and teardown

Run these from the same shell that ran the example (`VAULT_ADDR` set, operator token exported as
`VAULT_TOKEN`, and for the dev server `ROOT_TOKEN` holding the root token). Commands with
`<PLACEHOLDER>` values need real values from the GitHub organization you own.

## 1. Revoke tokens issued through GitHub login

List token accessors and revoke the ones created by this mount (never print the tokens themselves):

```bash
vault list -format=json auth/token/accessors | jq -r '.[]' | head -n 20
```

Revoke one token by its accessor (the display name of a GitHub login token starts with `github-`):

```bash
vault token revoke -accessor "<ACCESSOR>"
```

Revoke every token whose parent was created by a GitHub login (bulk, useful after removing a user
from the organization):

```bash
vault token revoke -prefix "auth/github/login"
```

## 2. Rotate the GitHub PAT

The PAT is not stored in Vault — the user presents it at every login and Vault uses it only for that
request. Rotation therefore happens entirely on the GitHub side:

1. In GitHub, create a replacement PAT for the user with the `read:org` scope (and authorize it for
   the organization's SAML SSO if enforced).
2. Have automation or scripts start using the new PAT.
3. Revoke the old PAT in GitHub (Settings → Developer settings → Personal access tokens).

Because login tokens live at most `token_max_ttl` (4h in this example), no Vault change is needed;
if you suspect the old PAT was used to obtain tokens, also run the revoke command from section 1.

To pause logins while the PAT is being replaced, delete the user/team mappings (section 4) so any
new login gets only the config's `github-login` policy rather than workload policies.

## 3. Rotate or remove the organization configuration

The organization name, numeric ID, base URL and mount TTLs can be updated in place:

```bash
vault write auth/github/config \
  organization="<NEW_GITHUB_ORG>" \
  organization_id=<NEW_GITHUB_ORG_ID> \
  token_policies="github-login" \
  token_ttl=1h \
  token_max_ttl=4h
```

There is no documented delete endpoint for `auth/github/config`. To clear the configuration, disable
and re-enable the mount (sections 5 and 6).

## 4. Remove team and user mappings

Delete a single mapping:

```bash
vault delete auth/github/map/teams/dev
vault delete auth/github/map/users/<GITHUB_USER>

vault read auth/github/map/teams/dev        # empty / no value after delete
vault list auth/github/map/teams
vault list auth/github/map/users
```

Or overwrite the mapping with an empty policy list so the key stays but grants nothing extra:

```bash
vault write auth/github/map/teams/dev value=""
```

Tokens already issued keep their policies until they expire or are revoked (section 1).

## 5. Disable the mount

```bash
vault auth disable github/
vault auth list -detailed | awk 'NR==1 || /^github\//'   # header only; mount gone
```

Disabling the mount revokes all tokens it issued and removes its config and maps.

## 6. Delete the policies

```bash
vault policy delete github-login
vault policy delete github-admin
vault policy list
```

## 7. Stop the dev server and clean up local state

On the in-memory dev server, stop Terminal 1 with `Ctrl+C` (all data is discarded). Then clear the
shell, the token helper file and any PAT left in the environment:

```bash
unset VAULT_ADDR VAULT_TOKEN ROOT_TOKEN VAULT_AUTH_GITHUB_TOKEN
rm -f ~/.vault-token
```

If you exported `<GITHUB_PAT>` or wrote it to a file for the login step, clear the shell history or
delete the file and revoke the PAT in GitHub.
