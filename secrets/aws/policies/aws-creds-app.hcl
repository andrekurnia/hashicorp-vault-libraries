# Application policy: read one AWS role's leased credentials from the aws mount.
#
# The `app-readonly` role is configured with credential_type = assumed_role and
# role_arns = one target IAM role. Reading aws/creds/app-readonly returns a
# short-lived STS credential set (access_key, secret_key, session_token) with a
# lease bounded by the role's default_sts_ttl / max_sts_ttl.
#
# Least privilege: this policy grants exactly one capability on exactly one
# path. Role administration, aws/config/* (including rotate-root), lease
# renewal and role listing stay with operators.

# Issue credentials for the app-readonly role. The HTTP API is
# GET /v1/aws/creds/:name, so generating credentials needs `read` - not
# create or update.
path "aws/creds/app-readonly" {
  capabilities = ["read"]
}
