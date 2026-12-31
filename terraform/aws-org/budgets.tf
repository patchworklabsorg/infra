resource "aws_budgets_budget" "budget" {
  for_each = local.budgets

  name         = each.key
  budget_type  = "COST"
  time_unit    = "MONTHLY"
  limit_amount = each.value.limit
  limit_unit   = "USD"
  tags         = each.value.tags

  dynamic "cost_filter" {
    for_each = each.value.account == null ? [] : [each.value.account]
    content {
      name   = "LinkedAccount"
      values = [aws_organizations_account.account[cost_filter.value].id]
    }
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    notification_type          = "ACTUAL"
    threshold                  = each.value.threshold
    threshold_type             = each.value.threshold_type
    subscriber_email_addresses = [local.budget_email]
  }
}
