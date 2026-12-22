# Vault password policy for database-generated passwords (root rotation, dynamic users
# unless a role overrides it via credential_config.password_policy).
# Load with:
#   vault write sys/policies/password/db-passwords policy=@config/password-policy.hcl
# Then reference it from a connection (`password_policy="db-passwords"`) or a role's
# credential_config. Generated passwords satisfy the database server's password rules.

length = 24

rule "charset" {
  charset = "abcdefghijklmnopqrstuvwxyz"
}

rule "charset" {
  charset = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
}

rule "charset" {
  charset = "0123456789"
}

rule "charset" {
  charset = "!@#$%^&*()-_=+"
}
