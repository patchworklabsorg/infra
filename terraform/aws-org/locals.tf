locals {
  management_account_id = "498266654197"

  ous = toset(["Infrastructure", "Sandbox", "Workloads"])

  # ou = null puts the account in the root. Only the management account is there.
  accounts = {
    management = { name = "Patchwork Labs", email = var.account_emails.management, ou = null }
    infra      = { name = "patchwork-infra", email = var.account_emails.infra, ou = "Infrastructure" }
    sandbox    = { name = "patchwork-sandbox", email = var.account_emails.sandbox, ou = "Sandbox" }
  }

  # An alert goes to budget_email when the actual cost is above the threshold.
  budget_email = "mayonej@patchworklabs.org"
  budgets = {
    zero-spend = { limit = "1.0", threshold = 0.01, threshold_type = "ABSOLUTE_VALUE", account = null }
    monthly-20 = { limit = "20.0", threshold = 80, threshold_type = "PERCENTAGE", account = null }
    sandbox-10 = { limit = "10.0", threshold = 80, threshold_type = "PERCENTAGE", account = "sandbox" }
  }
}
