# terraform

Terraform roots for Patchwork Labs. Each root is one directory with its own state.

## Which tool owns what

Use one tool for each thing. Never manage one thing with two tools.

| Tool | Owns |
|---|---|
| Terraform | Resources that an API creates and deletes. |
| Ansible | Configuration of the Windows hosts, AD and thimble. |
| NixOS | Configuration of the Linux hosts. |

## Roots

| Root | Manages |
|---|---|
| `gcp-org/` | The Google Cloud organization: budget, kill switch and PAM. |
| `proxmox/` | Proxmox VMs. |
| `workspace/` | Google Workspace. |
| `github/` | The GitHub organization. |
| `aws-org/` | The AWS organization: accounts, policies, access and budgets. |

## State

Every root keeps its state in the Cloudflare R2 bucket `patchwork-tfstate` (account Patchwork Labs), key `<root>/terraform.tfstate`. The state does not depend on Google Cloud, AWS or the lab.

The token is in 1Password, vault `Patchwork Labs`, item `Terraform state R2`. You need the 1Password CLI (`op`). The token reads and writes the state of every root, so treat it as an admin credential.

Always use the `tf` script of the root, not plain `tofu` or `terraform`. R2 has no object versioning, so `./tf` saves a copy of the state to `~/.local/state/patchwork-tfstate/<root>/` before and after each command that writes. To restore a copy, run `./tf state push -force <file>`.

`./tf` refuses to write when the state is empty. For the first apply of a new root, such as `workspace`, set `TF_ALLOW_EMPTY_STATE=1`.

Before 2026-12-31 the state was in the GCS bucket `pwl-tfstate`. The old objects are still there. Do not use them. In a checkout from before that date, run `./tf init -reconfigure` in each root.

## Credentials

Credentials come only from environment variables, `gcloud`, the AWS CLI (SSO) or 1Password. Never put credentials in a file in this repo.

The file `terraform.tfvars` is git-ignored. So are `*.auto.tfvars`, `.terraform/` and `*.tfstate*`. See `terraform/.gitignore`.

## Workspace service account

The `gcp-org` root creates the service account `tf-workspace`. The `workspace/` root impersonates it to manage Google Workspace. The account has no keys.

The group `gcp-admins` has `roles/iam.serviceAccountTokenCreator` on the account.

A super admin must add domain-wide delegation by hand. Terraform cannot do this step. Open the Admin console, go to Security, Access and data control, API controls, Domain-wide delegation. Add the client ID from the output `tf_workspace_service_account_client_id` with these scopes:

- `https://www.googleapis.com/auth/admin.directory.orgunit`
- `https://www.googleapis.com/auth/admin.directory.group`
- `https://www.googleapis.com/auth/admin.directory.group.member`
- `https://www.googleapis.com/auth/apps.groups.settings`

## Commands

Run the format check from the repo root with `nix flake check`. Enter the dev shell with `nix develop`. The shell has `tofu` and `gcloud`. It does not have `op`, or the `terraform` 1.11 or newer that `gcp-org` needs: install them on the machine.

In each root, run `./tf init` once, and then `./tf <command>`.

`gcp-org` uses HashiCorp Terraform. The other roots use OpenTofu. The `tf` script of `gcp-org` asks PAM for access before any command that writes.
