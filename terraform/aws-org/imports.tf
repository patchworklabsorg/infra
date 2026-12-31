# These objects were made by hand on 2026-12-30. The import blocks adopt them
# into state. Keep this file: R2 has no versioning, and
# these blocks rebuild the state if it is lost. The maps list only the objects of
# that day: do not add new ones.

locals {
  import_sso     = "arn:aws:sso:::instance/ssoins-72235b5d9d46456e"
  import_admin   = "arn:aws:sso:::permissionSet/ssoins-72235b5d9d46456e/ps-7223cbdd7bed0147"
  import_store   = "d-90666b08c8"
  import_group   = "d45894e8-d081-708d-d83b-4e903ebb4cf0"
  import_members = { "mayonej@patchworklabs.org" = "c428d458-a011-70b6-0f12-9f7f10d48ba2" }

  import_budgets = toset(["zero-spend", "monthly-20", "sandbox-10"])

  import_ous = {
    Infrastructure = "ou-7cff-g0blzdd0"
    Sandbox        = "ou-7cff-bpk0t04i"
    Workloads      = "ou-7cff-khnuth57"
  }

  import_accounts = {
    management = "498266654197"
    infra      = "547465043465"
    sandbox    = "935768764389"
  }
}

import {
  to = aws_organizations_organization.org
  id = "o-zf7uhs7x8g"
}

import {
  for_each = local.import_ous
  to       = aws_organizations_organizational_unit.ou[each.key]
  id       = each.value
}

import {
  for_each = local.import_accounts
  to       = aws_organizations_account.account[each.key]
  id       = each.value
}

import {
  to = aws_iam_organizations_features.root_access
  id = "o-zf7uhs7x8g"
}

import {
  to = aws_organizations_policy.deny_leave_and_close
  id = "p-4nmk2ou8"
}

import {
  to = aws_organizations_policy_attachment.deny_leave_and_close_root
  id = "r-7cff:p-4nmk2ou8"
}

import {
  to = aws_identitystore_group.aws_admins
  id = "${local.import_store}/${local.import_group}"
}

import {
  for_each = { for k, v in local.import_members : k => v if contains(local.aws_admins, k) }
  to       = aws_identitystore_group_membership.aws_admins[each.key]
  id       = "${local.import_store}/${each.value}"
}

import {
  to = aws_ssoadmin_permission_set.administrator
  id = "${local.import_admin},${local.import_sso}"
}

import {
  to = aws_ssoadmin_managed_policy_attachment.administrator
  id = "arn:aws:iam::aws:policy/AdministratorAccess,${local.import_admin},${local.import_sso}"
}

import {
  for_each = local.import_accounts
  to       = aws_ssoadmin_account_assignment.aws_admins[each.key]
  id       = "${local.import_group},GROUP,${each.value},AWS_ACCOUNT,${local.import_admin},${local.import_sso}"
}

import {
  for_each = setintersection(local.import_budgets, keys(local.budgets))
  to       = aws_budgets_budget.budget[each.key]
  id       = "498266654197:${each.key}"
}
