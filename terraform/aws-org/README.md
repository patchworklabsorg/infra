# terraform/aws-org

This root manages the AWS organization of Patchwork Labs. Everything is in `us-east-1`.

## What it manages

- The organization, its OUs and its accounts.
- Central root access for the member accounts.
- The service control policy `DenyLeaveAndCloseAccount`. It does not limit the management account.
- The service control policy `DenyOutsideUsEast1`. In the OUs of `region_limited_ous` in `locals.tf`, it blocks regional services and new S3 buckets outside `us-east-1`. Global services are exempt.
- The CloudTrail trail `patchwork-org`. It records the management events of all accounts and Regions. The logs are in an S3 bucket in the infra account for one year. Terraform reaches that account through its role `OrganizationAccountAccessRole`, so keep the role.
- IAM Identity Center: the group `aws-admins`, its members, the permission set and the account assignments.
- The budgets.

The organization, OUs, accounts, trail, log bucket, `aws-admins`, the permission set, its policy and the account assignments have `prevent_destroy`.

It does not manage users. They sync from Entra by SCIM. Do not run workloads in the management account.

One object is not in Terraform: the direct `AdministratorAccess` assignment of `mayonej` on the management account.

## Set up

You need the AWS CLI and the 1Password CLI (`op`), with access to the `Patchwork Labs` vault. The dev shell does not have them.

1. Run `nix develop` in the repo root.
2. For the first time only, run `aws configure sso --profile patchwork`. Use region `us-east-1`, the management account and the role `AdministratorAccess`. Then run `aws sso login --profile patchwork`.
3. Create `terraform.tfvars` with `account_emails`. See `variables.tf`. Git ignores this file, because the repo is public.
4. Run `./tf init`, then `./tf plan`. Always use `./tf`, because plain `tofu` saves no copy of the state.

## State

The state is in the Cloudflare R2 bucket `patchwork-tfstate`, key `aws-org/terraform.tfstate`. It does not depend on Google Cloud, AWS or the lab.

The token is in 1Password, vault `Patchwork Labs`, item `Terraform state R2`, with the fields `access_key_id`, `secret_access_key` and `endpoint`. It has access to this bucket only.

R2 has no object versioning. `./tf` saves a copy to `~/.local/state/patchwork-tfstate/aws-org/` before and after each command that writes. To restore a copy, run `./tf state push -force <file>`. It replaces the state in R2, so check first that nobody else runs `./tf`.

Keep `imports.tf`. If the state is lost, it adopts the original objects again. Before you apply, adopt newer objects, such as the trail and its bucket, with `TF_ALLOW_EMPTY_STATE=1 ./tf import`.

## Conventions

- Accounts: `patchwork-<project>-<env>` or `patchwork-<purpose>`.
- Tags: `project`, `env`, `owner`, `managed-by=terraform`. The default values are in `default_tags` in `locals.tf`. The root of the organization has no tags. The organization itself, the root access features, `aws-admins` and the assignments cannot have tags.
