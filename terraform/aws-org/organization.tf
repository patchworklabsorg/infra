resource "aws_organizations_organization" "org" {
  feature_set          = "ALL"
  enabled_policy_types = ["SERVICE_CONTROL_POLICY"]

  aws_service_access_principals = [
    "cloudtrail.amazonaws.com",
    "iam.amazonaws.com",
    "sso.amazonaws.com",
  ]

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_organizations_organizational_unit" "ou" {
  for_each = local.ous

  name      = each.key
  parent_id = aws_organizations_organization.org.roots[0].id
  tags      = each.value

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_organizations_account" "account" {
  for_each = local.accounts

  name      = each.value.name
  email     = each.value.email
  parent_id = each.value.ou == null ? aws_organizations_organization.org.roots[0].id : aws_organizations_organizational_unit.ou[each.value.ou].id
  tags      = each.value.tags

  lifecycle {
    prevent_destroy = true
  }
}

# Root access to the member accounts is managed from the management account.
resource "aws_iam_organizations_features" "root_access" {
  enabled_features = [
    "RootCredentialsManagement",
    "RootSessions",
  ]
}

# A service control policy does not limit the management account.
resource "aws_organizations_policy" "deny_leave_and_close" {
  name        = "DenyLeaveAndCloseAccount"
  description = "Prevents member accounts from leaving the organization and self closure"
  type        = "SERVICE_CONTROL_POLICY"

  content = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Deny"
      Action = [
        "organizations:LeaveOrganization",
        "account:CloseAccount",
      ]
      Resource = "*"
    }]
  })
}

resource "aws_organizations_policy_attachment" "deny_leave_and_close_root" {
  policy_id = aws_organizations_policy.deny_leave_and_close.id
  target_id = aws_organizations_organization.org.roots[0].id
}
