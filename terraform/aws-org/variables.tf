# This repo is public, so the sign-in emails of the accounts are not in it.
# Set them in terraform.tfvars, which git ignores.
variable "account_emails" {
  description = "The root email of each account, with the same keys as local.accounts."
  type        = map(string)
}
