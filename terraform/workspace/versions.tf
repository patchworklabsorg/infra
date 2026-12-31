terraform {
  required_version = ">= 1.10.0"

  required_providers {
    googleworkspace = {
      source  = "hashicorp/googleworkspace"
      version = "~> 0.7"
    }
  }

  # Cloudflare R2, through its S3 API. ./tf gives the endpoint at init. The
  # credentials come from 1Password through ../r2/awsconfig.
  backend "s3" {
    bucket              = "patchwork-tfstate"
    key                 = "workspace/terraform.tfstate"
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

# Credentials are never in files. The provider uses Application Default
# Credentials. Set the impersonated admin and the service account with the
# GOOGLEWORKSPACE_IMPERSONATED_USER_EMAIL and GOOGLEWORKSPACE_SERVICE_ACCOUNT
# environment variables. See README.md.
provider "googleworkspace" {
  customer_id = var.customer_id

  oauth_scopes = [
    "https://www.googleapis.com/auth/admin.directory.orgunit",
    "https://www.googleapis.com/auth/admin.directory.group",
    "https://www.googleapis.com/auth/admin.directory.group.member",
    "https://www.googleapis.com/auth/apps.groups.settings",
  ]
}
