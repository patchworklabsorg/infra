# The exempt actions are the global services from the AWS Control Tower Region deny
# control, plus the read calls that the console makes outside us-east-1:
# https://docs.aws.amazon.com/controltower/latest/controlreference/primary-region-deny-policy.html
#
# Bedrock cross-Region inference does not work under this policy, because it also
# sends requests to other Regions.
resource "aws_organizations_policy" "deny_outside_us_east_1" {
  name        = "DenyOutsideUsEast1"
  description = "Blocks regional services outside us-east-1"
  type        = "SERVICE_CONTROL_POLICY"

  content = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "DenyOutsideUsEast1"
      Effect = "Deny"
      NotAction = [
        "account:*",
        "artifact:*",
        "aws-marketplace:*",
        "aws-portal:*",
        "billing:*",
        "budgets:*",
        "ce:*",
        "cloudfront:*",
        "consolidatedbilling:*",
        "cur:*",
        "ec2:DescribeRegions",
        "ecr-public:*",
        "freetier:*",
        "globalaccelerator:*",
        "health:*",
        "iam:*",
        "invoicing:*",
        "networkmanager:*",
        "notifications:*",
        "notifications-contacts:*",
        "organizations:*",
        "payments:*",
        "pricing:*",
        "resource-explorer-2:*",
        "route53:*",
        "route53domains:*",
        "s3:GetAccountPublicAccessBlock",
        "s3:GetBucketLocation",
        "s3:ListAllMyBuckets",
        "s3:PutAccountPublicAccessBlock",
        "savingsplans:*",
        "shield:*",
        "sso:*",
        "sts:*",
        "support:*",
        "supportplans:*",
        "tag:GetResources",
        "tax:*",
        "trustedadvisor:*",
        "waf:*",
        "wafv2:*",
      ]
      Resource = "*"
      Condition = {
        StringNotEquals = { "aws:RequestedRegion" = "us-east-1" }
      }
    }]
  })
}

resource "aws_organizations_policy_attachment" "deny_outside_us_east_1" {
  for_each = local.region_limited_ous

  policy_id = aws_organizations_policy.deny_outside_us_east_1.id
  target_id = aws_organizations_organizational_unit.ou[each.key].id
}
