terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # Cloudflare R2, through its S3 API. ./tf gives the endpoint at init. The
  # credentials come from 1Password through ../r2/awsconfig, so they are separate
  # from AWS_PROFILE and are never written to disk.
  backend "s3" {
    bucket              = "patchwork-tfstate"
    key                 = "aws-org/terraform.tfstate"
    region              = "auto"
    profile             = "r2-tfstate"
    shared_config_files = ["../r2/awsconfig"]
    use_lockfile        = true
    use_path_style      = true

    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
  }
}

# Auth: sign in with `aws sso login --profile patchwork` and set
# AWS_PROFILE=patchwork. Never put a key in a file.
# allowed_account_ids stops a run that uses the profile of a member account.
provider "aws" {
  region              = "us-east-1"
  allowed_account_ids = [local.management_account_id]

  # A resource for one account or environment overrides project and env.
  default_tags {
    tags = local.default_tags
  }
}

# The infra account. Organizations made this role in it, and the management
# account can assume it.
provider "aws" {
  alias               = "infra"
  region              = "us-east-1"
  allowed_account_ids = [local.infra_account_id]

  assume_role {
    role_arn = "arn:aws:iam::${local.infra_account_id}:role/OrganizationAccountAccessRole"
  }

  default_tags {
    tags = local.default_tags
  }
}
