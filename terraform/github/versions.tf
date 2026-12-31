terraform {
  required_version = ">= 1.10.0"

  required_providers {
    github = {
      source  = "integrations/github"
      version = "~> 6.13"
    }
  }

  # Cloudflare R2, through its S3 API. ./tf gives the endpoint at init. The
  # credentials come from 1Password through ../r2/awsconfig.
  backend "s3" {
    bucket              = "patchwork-tfstate"
    key                 = "github/terraform.tfstate"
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

# Auth: set GITHUB_TOKEN in the environment. Never put a token in a file.
# Example: export GITHUB_TOKEN="$(gh auth token)"
provider "github" {
  owner = "patchworklabsorg"
}
