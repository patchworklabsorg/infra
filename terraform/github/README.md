# terraform/github

This root manages the GitHub org `patchworklabsorg` with the `integrations/github` provider.

## What it manages

- Repositories: visibility, description, features, merge settings and default branch.
- Teams, team members and team access to repositories.
- Org members and their roles.
- Org settings in `settings.tf`, with the live values. The org does not require two-factor authentication. Members can create repositories.
- Rulesets on the default branch of `weave`, `infra`, `dns` and `core`.
- A merge queue on the default branch of every public repository.
- A code owner review on `krater`, for the paths in its `.github/CODEOWNERS` only (`local.owner_reviews`).

It does not manage repo contents, secrets, Actions variables, webhooks or two-factor authentication.

Every repository has `prevent_destroy` and `archive_on_destroy = true`. Org members have `prevent_destroy`.

State is in the Cloudflare R2 bucket `patchwork-tfstate`. See `terraform/README.md`.

## Auth

Never put a token in a file. The provider reads `GITHUB_TOKEN` from the environment.

```bash
export GITHUB_TOKEN="$(gh auth token)"
```

The token owner must be an owner of the org. Use one of these token types:

- Classic personal access token with the scopes `repo` and `admin:org`.
- Fine-grained token or GitHub App. Give it these permissions:
  - Repository: Administration (write), Metadata (read).
  - Organization: Members (write), Administration (write).

Rulesets with a `User` bypass actor and team changes need org owner rights.

You also need the state token from 1Password. See `terraform/README.md`.

## First plan

The `import` blocks in `imports.tf` adopt the existing objects. The first plan must import them and change nothing.

1. Run `./tf init`.
2. Run `./tf plan`.
3. Check that the plan shows imports only. Fix `locals.tf` if it shows a change.
4. Run `./tf apply`.
5. Delete `imports.tf` in a later PR.

Expect small in-place updates on the first plan for provider-only fields, for example `archive_on_destroy`. The provider cannot read them from GitHub. These updates send the same values that GitHub already has.

Two things are not in the provider schema, so this root cannot manage them: the ruleset option `require_extra_approval_for_unattributed_changes` and the ruleset `dismissal_restriction`. Leave them as they are in the web UI.

## Add a repository

1. Add an entry to `local.repos` in `locals.tf`.
2. Run `./tf plan`. The plan creates the repository.
3. To give a team access, add the repository to `local.team_repos`.
4. To require a review on the default branch, add an entry to `local.rulesets`.
5. A public repository gets a merge queue. See the next section.

While `imports.tf` exists, its import blocks cover every entry in `local.repos`. A repository that GitHub does not know yet must set `exists = false`, or the plan fails on the import. Remove `exists` after `imports.tf` is deleted.

## Merge queue

Every public repository that is not archived gets a merge queue on its default branch. To leave one out, set `merge_queue = false` in its `local.repos` entry. Private repositories have no queue, because GitHub gives them one only on Enterprise Cloud.

The queue tests only the checks in `checks`. With no `checks`, it merges without a test. To add a check:

1. Add `merge_group:` to the `on:` block of the workflow, and merge that first. A required check that does not run on `merge_group` stops the queue.
2. Add the job name to `checks` in `local.repos`. Do not add a job that has a `paths:` filter: it never reports on other pull requests, and they wait forever.
3. Set `queue_timeout` if the checks can take more than 30 minutes.

The queue blocks direct pushes to the default branch. Org owners can bypass it. A new repository is empty, so add it in two steps: set `default_branch = null`, apply, and push `main`. Then remove `default_branch` and apply again, which adds the queue.

## Add a team member

1. Add the user name and role to the team in `local.team_members`.
2. If the user is not in the org, add the user to `local.org_members` first.
3. Run `./tf plan` and `./tf apply`.

To add a team, add an entry to `local.teams`. Set `parent` to another team key or `null`.

## Drift

Settings that you change in the web UI show as drift in the next plan. The next apply reverts them. Make the change in `locals.tf` instead.
