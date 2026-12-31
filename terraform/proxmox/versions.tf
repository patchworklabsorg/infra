terraform {
  required_version = ">= 1.10.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.70"
    }
  }

  # Cloudflare R2, through its S3 API. ./tf gives the endpoint at init. The
  # credentials come from 1Password through ../r2/awsconfig.
  backend "s3" {
    bucket              = "patchwork-tfstate"
    key                 = "proxmox/terraform.tfstate"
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
