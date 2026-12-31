# Users sync from Entra by SCIM. This root only looks them up.
data "aws_ssoadmin_instances" "this" {}

locals {
  sso_instance_arn  = one(data.aws_ssoadmin_instances.this.arns)
  identity_store_id = one(data.aws_ssoadmin_instances.this.identity_store_ids)
  aws_admins        = toset(["mayonej@patchworklabs.org"])
}

data "aws_identitystore_user" "admin" {
  for_each = local.aws_admins

  identity_store_id = local.identity_store_id

  alternate_identifier {
    unique_attribute {
      attribute_path  = "UserName"
      attribute_value = each.key
    }
  }
}

# The group, the permission set, its policy and the assignments have
# prevent_destroy: without one of them, nobody can sign in to AWS except as the root user.
#
# This group is in AWS, not in Entra: the Entra tenant has no P1 licence.
resource "aws_identitystore_group" "aws_admins" {
  identity_store_id = local.identity_store_id
  display_name      = "aws-admins"

  lifecycle {
    prevent_destroy = true

    precondition {
      condition     = length(local.aws_admins) > 0
      error_message = "aws-admins must have a member, or nobody can sign in through it."
    }
  }
}

resource "aws_identitystore_group_membership" "aws_admins" {
  for_each = local.aws_admins

  identity_store_id = local.identity_store_id
  group_id          = aws_identitystore_group.aws_admins.group_id
  member_id         = data.aws_identitystore_user.admin[each.key].user_id
}

resource "aws_ssoadmin_permission_set" "administrator" {
  name             = "AdministratorAccess"
  instance_arn     = local.sso_instance_arn
  session_duration = "PT4H"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_ssoadmin_managed_policy_attachment" "administrator" {
  instance_arn       = local.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.administrator.arn
  managed_policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_ssoadmin_account_assignment" "aws_admins" {
  for_each = local.accounts

  instance_arn       = local.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.administrator.arn
  principal_type     = "GROUP"
  principal_id       = aws_identitystore_group.aws_admins.group_id
  target_type        = "AWS_ACCOUNT"
  target_id          = aws_organizations_account.account[each.key].id

  lifecycle {
    prevent_destroy = true
  }
}
