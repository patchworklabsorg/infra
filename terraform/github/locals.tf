locals {
  # Live values read from the org on 2026-10-14.
  # Keys are GitHub repository names.
  repos = {
    "krater" = {
      description   = "The management utility for Project Ganymede"
      visibility    = "public"
      wiki          = false
      projects      = true
      delete_branch = true
      # sandbox and agent-update run on pull requests only. In the queue they are skipped, which counts as passed.
      checks = ["test", "runner", "sandbox", "agent-update"]
      # CI builds an image for the tip of each push, and every commit needs one.
      queue_group = 1
    }
    "quilt" = {
      description = "Central funding and records system for Patchwork Labs patches"
      visibility  = "private"
      wiki        = true
      projects    = true
    }
    "weave" = {
      description   = "The central identity provider for Patchwork Labs."
      visibility    = "public"
      homepage_url  = "https://weave.patchworklabs.org"
      wiki          = false
      projects      = false
      update_branch = true
      signoff       = true
      checks        = ["migration_versions", "scan_ruby", "lint", "zeitwerk_check", "annotate_check"]
      queue_timeout = 15
    }
    "infra" = {
      description = "patchwork declarative infra"
      visibility  = "public"
      wiki        = false
      projects    = false
      checks      = ["check"]
      # A cold build of every host takes much longer than the usual 7 minutes.
      queue_timeout = 60
    }
    "infra-vault" = {
      description = "Ansible vault for patchworklabsorg/infra (private)"
      visibility  = "private"
      wiki        = true
      projects    = true
    }
    "patchworklabs.org" = {
      description  = ""
      visibility   = "public"
      homepage_url = "https://patchworklabs.org"
      wiki         = false
      projects     = false
    }
    "core" = {
      description    = "Services and other configuration on the Core VM running NixOS"
      visibility     = "public"
      default_branch = "trunk"
      archived       = true
      alerts         = false
      wiki           = false
      projects       = true
    }
    "internal-docs" = {
      description = "What each Patchwork Labs system is, and which names are taken"
      visibility  = "private"
      wiki        = true
      projects    = true
    }
    "selvage" = {
      description = ""
      visibility  = "private"
      wiki        = true
      projects    = true
    }
    "dns" = {
      description = "Declarative DNS Infrastructure for Patchwork Labs"
      visibility  = "public"
      wiki        = false
      projects    = false
      checks      = ["yaml syntax", "dns records", "tools tests"]
      # deploy.yml refuses a push that deletes more than 3 records in total.
      queue_group = 1
    }
    "weave-kyc-proposal" = {
      description  = "VERY PRIVATE/INTERNAL - Jasper's proposal for weave kyc (not called kyc)"
      visibility   = "private"
      homepage_url = "https://weave-kyc-proposal.patchworklabs.org"
      wiki         = false
      projects     = false
    }
    ".github" = {
      description = ""
      visibility  = "private"
      # The repo is empty, so it has no default branch yet.
      default_branch = null
      wiki           = false
      projects       = true
      merge_commit   = true
      rebase_merge   = true
    }
    "stash" = {
      description = "The Patchwork Labs archive: web pages, repositories, documents and media, kept as submitted"
      visibility  = "public"
      wiki        = false
      projects    = false
      checks      = ["scan_ruby", "lint", "herb", "test", "build"]
      # As for krater: one image for each push.
      queue_group = 1
    }
  }

  # Every repo has a merge queue unless it sets `merge_queue = false`. GitHub
  # has no queue for a private repo below Enterprise Cloud, and no org ruleset
  # can require one, so this is where the default lives.
  # checks = CI jobs that must pass. Each one must run on `merge_group`, or the
  # queue stops. queue_timeout = minutes the queue waits for them. queue_group =
  # most pull requests in one push to the branch.
  merge_queues = {
    for k, v in local.repos : k => {
      checks  = try(v.checks, [])
      timeout = try(v.queue_timeout, 30)
      group   = try(v.queue_group, 5)
    }
    if v.visibility == "public" && !try(v.archived, false) && try(v.default_branch, "main") != null && try(v.merge_queue, true)
  }

  # Org owners. Everyone else is a member.
  org_members = {
    "domvt"           = "admin"
    "jaspermayone"    = "admin"
    "taciturnaxolotl" = "admin"
    "Adambomb210"     = "member"
    "opticaldrive"    = "member"
    "pwlbot"          = "member"
  }

  # parent = key of another team in this map, or null.
  # team_id is the numeric ID, used only by the import blocks.
  teams = {
    "board-of-directors" = {
      name        = "Board of Directors"
      description = "Patchwork's Official Board of Directors"
      parent      = null
      team_id     = "13764277"
    }
    "dns-frens" = {
      name        = "dns-frens"
      description = "Maintainers of the Patchwork DNS"
      parent      = null
      team_id     = "13772583"
    }
    "infra" = {
      name        = "Infra"
      description = "Core team maintaining infra"
      parent      = null
      team_id     = "13772584"
    }
    "weave" = {
      name        = "Weave"
      description = "Parent Level team for our IDP (Weave) team"
      parent      = null
      team_id     = "14021296"
    }
    "weave-committers" = {
      name        = "weave-committers"
      description = "Core Weave (IDP) Team (merge access, etc)"
      parent      = "weave"
      team_id     = "14013373"
    }
    "weave-read" = {
      name        = "weave-read"
      description = "Read Only perms on Weave repos"
      parent      = "weave"
      team_id     = "14021309"
    }
    "weave-writers" = {
      name        = "weave-writers"
      description = "write level permissions on weave"
      parent      = "weave"
      team_id     = "14021259"
    }
  }

  root_teams  = { for k, v in local.teams : k => v if v.parent == null }
  child_teams = { for k, v in local.teams : k => v if v.parent != null }

  # team slug => github username => role (member or maintainer).
  # Org owners manage every team, so jaspermayone is a plain member.
  team_members = {
    "board-of-directors" = { jaspermayone = "member", domvt = "maintainer", taciturnaxolotl = "maintainer" }
    "dns-frens"          = { jaspermayone = "member" }
    "infra"              = { jaspermayone = "member" }
    "weave"              = { jaspermayone = "member", Adambomb210 = "member" }
    "weave-committers"   = { jaspermayone = "member" }
    "weave-read"         = { jaspermayone = "member", Adambomb210 = "member" }
    "weave-writers"      = { jaspermayone = "member", Adambomb210 = "member" }
  }

  # team slug => repo name => permission (pull, triage, push, maintain, admin).
  team_repos = {
    "board-of-directors" = { ".github" = "push", "internal-docs" = "pull" }
    "dns-frens"          = { "dns" = "push" }
    "infra"              = { "dns" = "maintain", "core" = "push", "infra" = "maintain" }
    "weave-committers"   = { "weave" = "maintain" }
    "weave-read"         = { "weave" = "pull" }
    "weave-writers"      = { "weave" = "push" }
  }

  team_member_pairs = merge([
    for team, users in local.team_members : {
      for user, role in users : "${team}/${user}" => { team = team, user = user, role = role }
    }
  ]...)

  team_repo_pairs = merge([
    for team, repos in local.team_repos : {
      for repo, permission in repos : "${team}/${repo}" => { team = team, repo = repo, permission = permission }
    }
  ]...)

  # One ruleset per repo, named "main". ruleset_id is used only by the import blocks.
  # reviewer_team = key of a team in local.teams, or null for no required reviewer.
  # actor_id null means the actor type has no ID (OrganizationAdmin).
  rulesets = {
    "weave" = {
      ruleset_id    = "8095206"
      include       = ["~DEFAULT_BRANCH", "refs/heads/main"]
      reviewer_team = "weave-committers"
      require_owner = true
      bypass = [
        { actor_type = "OrganizationAdmin", actor_id = null, bypass_mode = "always" },
        { actor_type = "User", actor_id = 65788728, bypass_mode = "exempt" },
      ]
    }
    "infra" = {
      ruleset_id    = "24858548"
      include       = ["~DEFAULT_BRANCH", "refs/heads/main"]
      reviewer_team = "infra"
      require_owner = true
      bypass = [
        { actor_type = "OrganizationAdmin", actor_id = null, bypass_mode = "always" },
        { actor_type = "User", actor_id = 65788728, bypass_mode = "exempt" },
      ]
    }
    "dns" = {
      ruleset_id    = "24858934"
      include       = ["~DEFAULT_BRANCH", "refs/heads/main"]
      reviewer_team = "dns-frens"
      require_owner = true
      bypass = [
        { actor_type = "OrganizationAdmin", actor_id = null, bypass_mode = "always" },
        { actor_type = "User", actor_id = 65788728, bypass_mode = "exempt" },
      ]
    }
    "core" = {
      ruleset_id    = "7227609"
      include       = ["~DEFAULT_BRANCH", "refs/heads/trunk"]
      reviewer_team = null
      require_owner = false
      bypass = [
        { actor_type = "OrganizationAdmin", actor_id = null, bypass_mode = "always" },
      ]
    }
  }

  # Repos where only the paths in .github/CODEOWNERS need a review, from their owner. All else merges as before.
  # bypass_user = the owner's numeric GitHub ID: nobody can approve their own pull request. Org owners can't bypass it.
  owner_reviews = {
    # What runs on partner machines (krater docs/compute/partner.md).
    "krater" = { bypass_user = 65788728 }
  }

  all_teams = merge(github_team.root, github_team.child)
}
