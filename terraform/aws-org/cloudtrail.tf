# The first copy of management events is free. Data events and Insights cost
# money, so they are off. The logs are in the infra account, because nothing
# except organization objects belongs in the management account.
locals {
  trail_name = "patchwork-org"
  trail_arn  = "arn:aws:cloudtrail:us-east-1:${local.management_account_id}:trail/${local.trail_name}"
}

resource "aws_s3_bucket" "cloudtrail" {
  provider = aws.infra

  bucket = "patchwork-cloudtrail-${local.infra_account_id}"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "cloudtrail" {
  provider = aws.infra

  bucket                  = aws_s3_bucket.cloudtrail.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Log validation shows that a log was changed or deleted. Versioning lets us
# get it back for 30 days.
resource "aws_s3_bucket_versioning" "cloudtrail" {
  provider = aws.infra

  bucket = aws_s3_bucket.cloudtrail.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "cloudtrail" {
  provider = aws.infra

  bucket = aws_s3_bucket_versioning.cloudtrail.bucket

  rule {
    id     = "expire-after-one-year"
    status = "Enabled"

    filter {}

    expiration {
      days = 365
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# CloudTrail can write here only for this trail. An admin of the infra account can
# also write and delete.
resource "aws_s3_bucket_policy" "cloudtrail" {
  provider = aws.infra

  # S3 can refuse two changes to one bucket at the same time.
  depends_on = [aws_s3_bucket_public_access_block.cloudtrail]

  bucket = aws_s3_bucket.cloudtrail.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "CloudTrailAclCheck"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = aws_s3_bucket.cloudtrail.arn
        Condition = { StringEquals = { "aws:SourceArn" = local.trail_arn } }
      },
      {
        Sid       = "CloudTrailWrite"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource = [
          "${aws_s3_bucket.cloudtrail.arn}/AWSLogs/${local.management_account_id}/*",
          "${aws_s3_bucket.cloudtrail.arn}/AWSLogs/${aws_organizations_organization.org.id}/*",
        ]
        Condition = {
          StringEquals = {
            "aws:SourceArn" = local.trail_arn
            "s3:x-amz-acl"  = "bucket-owner-full-control"
          }
        }
      },
    ]
  })
}

resource "aws_cloudtrail" "org" {
  name           = local.trail_name
  s3_bucket_name = aws_s3_bucket.cloudtrail.id

  is_organization_trail         = true
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  # The trail needs the trusted access of the organization and the bucket policy.
  depends_on = [
    aws_organizations_organization.org,
    aws_s3_bucket_policy.cloudtrail,
  ]

  lifecycle {
    prevent_destroy = true
  }
}
