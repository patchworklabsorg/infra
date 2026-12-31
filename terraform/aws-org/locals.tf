locals {
  management_account_id = "498266654197"
  infra_account_id      = "547465043465"

  default_tags = {
    project    = "aws-org"
    env        = "prod"
    owner      = "infra"
    managed-by = "terraform"
  }

  # The tags of each OU, account and budget override default_tags.
  ous = {
    Infrastructure = {}
    Sandbox        = { env = "sandbox" }
    Workloads      = {}
  }

  # The OUs that can use us-east-1 only.
  region_limited_ous = toset(["Sandbox"])

  # ou = null puts the account in the root. Only the management account is there.
  accounts = {
    management = { name = "Patchwork Labs", email = var.account_emails.management, ou = null, tags = {} }
    infra      = { name = "patchwork-infra", email = var.account_emails.infra, ou = "Infrastructure", tags = { project = "infra" } }
    sandbox    = { name = "patchwork-sandbox", email = var.account_emails.sandbox, ou = "Sandbox", tags = { project = "sandbox", env = "sandbox" } }
  }

  # An alert goes to budget_email when the actual cost is above the threshold.
  budget_email = "mayonej@patchworklabs.org"
  budgets = {
    # The CloudTrail logs cost about $0.20 to $0.50 a month, so this alert starts at $1.
    zero-spend = { limit = "1.0", threshold = 1, threshold_type = "ABSOLUTE_VALUE", account = null, tags = {} }
    monthly-20 = { limit = "20.0", threshold = 80, threshold_type = "PERCENTAGE", account = null, tags = {} }
    sandbox-10 = { limit = "10.0", threshold = 80, threshold_type = "PERCENTAGE", account = "sandbox", tags = { project = "sandbox", env = "sandbox" } }
  }
}
