# config/sentinel.hcl
# Vault Enterprise Sentinel CLI test configuration for the three policy files
# in this directory. It is used only for offline testing with the standalone
# `sentinel` CLI (run `sentinel test` from this directory); Vault itself never
# reads this file. Policies are installed in Vault with
# `vault write sys/policies/egp/...` or `vault write sys/policies/rgp/...`
# (see ../README.md and ../../install-policies.sh).

policy "deny-prod-delete" {
  source            = "./deny-prod-delete.sentinel"
  enforcement_level = "hard-mandatory"
}

policy "restrict-token-ttl" {
  source            = "./restrict-token-ttl.sentinel"
  enforcement_level = "hard-mandatory"
}

policy "restrict-token-policies" {
  source            = "./restrict-token-policies.sentinel"
  enforcement_level = "soft-mandatory"
}
