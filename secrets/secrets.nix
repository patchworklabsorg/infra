# agenix recipients for the secrets in this directory.
#
#   cd secrets && agenix -e <name>.age   # create or edit
#   cd secrets && agenix -r              # re-key after changing a recipient list
#
# The .age files are public in this repo. Only the listed keys can decrypt
# them. Re-keying needs a machine that holds one of the current keys.
let
  # Admins
  jsp = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHm7lo7umraewipgQu1Pifmoo/V8jYGDHjBTmt+7SOCe me@jaspermayone.com";

  # Hosts (/etc/ssh/ssh_host_ed25519_key.pub)
  alastor = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFwkC1CiWpLB10NNVaJwu4LSyiL0wM7ExI1VoKqIsgeG root@alastor-vnic";
  skein = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMyAEZuxPllSL4clx7Si8tvMfdSLv+v4/z19nz75oHtl";
  seam = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIpDr8Ilx3Nh4VOgDK4y54OTbt/ax2bExU+fv+aWSAB6";
  warp = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJoRstg6i9nq60YNVyKvlhsURUHnNGPXcR5eV6P6hmXH";
  hem = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHFHZ/2Q8x+Z9toPli2yQZpQ4e8dBMOqDAFyAFaxgsIE";
  batting = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEN68vw2ir+q4fMQV8WBJvH7WDG4D2uFjChwkkA93LJC";
  weft = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAbzni2Be82ORFcHSPVr7OPpfs80Py04JtwyCKc4L28X";
  hank = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICKNDAtCadjdzqG+5t6BncycydzqfqV3z02uvIejmO8S";
  twill = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIC36MDIDxfWE/HBZnWJfTQzTS2/9p1XtzoEQtHtF6aNl";
  #
  # Central DB passwords, one file per app and environment, password only:
  #   central-prod-<app>.age        recipients: jsp, skein
  #   restricted-prod-<app>.age     recipients: jsp, seam
  #   central-staging-<app>.age     recipients: jsp, hem
  #   restricted-staging-<app>.age  recipients: jsp, hem
  # The app host that connects needs the same file, so add it as a recipient.
  #
  # ad-join.age: the svc-lnx-join password only. Recipients: jsp and
  # every lab host.
  # Every host that joins the domain needs the file to build.
  #
  # weave-ldap.age: the svc-weave-ldap password only (ad/README.md, Weave).
  # Recipients: jsp and alastor, the host that runs Weave. To rotate: set a new password in AD, then `agenix -e`.
in
{
  # Weave (Patchwork IDP) runtime env. Must contain:
  #   RAILS_MASTER_KEY=...       (decrypts config/credentials)
  #   POSTGRES_PASSWORD=...      (Rails DB password + postgres container init)
  #   GITHUB_CLIENT_ID=...       (production GitHub app, for linking GitHub
  #   GITHUB_CLIENT_SECRET=...    profiles, patchworklabsorg/weave#108)
  #   DIDIT_API_KEY=...          (Didit live application: the ID check path,
  #   DIDIT_WORKFLOW_ID=...       weave docs/KYC.md "Digital ID". Values in the
  #   DIDIT_WEBHOOK_SECRET=...    1Password item "Weave — Didit live API key")
  "weave-env.age".publicKeys = [
    jsp
    alastor
  ];

  # svc-weave-ldap password (no newline). Set in AD on 2026-12-26.
  # Weave reads it from AD_BIND_PASSWORD_FILE (patchworklabsorg/weave#218).
  # hosts/alastor/weave.nix puts it in /run/weave-ad and mounts that directory.
  "weave-ldap.age".publicKeys = [
    jsp
    alastor
  ];

  # Weave staging (weave-staging.patchworklabs.org) runtime env. Same keys as
  # weave-env.age:
  #   RAILS_MASTER_KEY=...       (the staging credentials key, not production's)
  #   POSTGRES_PASSWORD=...      (staging Rails DB password + postgres container init)
  #   GITHUB_CLIENT_ID=...       (the GitHub app shared by staging and local dev,
  #   GITHUB_CLIENT_SECRET=...    not production's)
  "weave-staging-env.age".publicKeys = [
    jsp
    alastor
  ];

  # Krater staging (Project Ganymede portal, krater-staging.patchworklabs.org
  # on weft) runtime env. The keys it must contain are listed at the top of
  # ../modules/krater/default.nix. KRATER_DATABASE_URL holds the password in
  # central-staging-krater.age. `bin/new-krater-secrets staging` writes both
  # files. KRATER_SLACK_BOT_TOKEN and
  # KRATER_SLACK_SIGNING_SECRET come from a separate Slack app in a test
  # workspace, never the real Patchwork workspace.
  "krater-staging-env.age".publicKeys = [
    jsp
    weft
  ];

  # Krater production (krater.patchworklabs.org on weft) runtime env. Same keys
  # as staging. KRATER_DATABASE_URL holds the password in
  # central-prod-krater.age (skein). `bin/new-krater-secrets production` writes
  # both files. Production is off until hosts/weft/krater-production.nix turns
  # it on. Its Slack values come from the real Patchwork Slack app.
  "krater-env.age".publicKeys = [
    jsp
    weft
  ];

  # Quilt (quilt.patchworklabs.org on batting) runtime env. Must contain the
  # variables in docs/deploy.md of patchworklabsorg/quilt:
  #   RESTRICTED_DATABASE_URL=postgres://quilt:<password>@seam.wildebeest-stargazer.ts.net:5432/patchwork_central_restricted?sslmode=disable
  #     (<password> is the value in restricted-prod-quilt.age)
  #   SECRET_KEY_BASE=...
  #   WEAVE_ISSUER=...  WEAVE_CLIENT_ID=...  WEAVE_CLIENT_SECRET=...
  #   MERCURY_API_TOKEN=...  (read-only token)
  #   MERCURY_API_BASE=https://api.mercury.com/api/v1/
  #   MERCURY_WRITE_TOKEN=   (may be blank while QUILT_TOPUPS=off)
  #   QUILT_TOPUPS=off
  #   SLACK_APPROVALS_WEBHOOK_URL=https://hooks.slack.com/services/...   (optional)
  "quilt-env.age".publicKeys = [
    jsp
    batting
  ];

  # Krater staging's role password in patchwork_central on hem (:5432).
  # Password only. weft does not get this file: the same password is in
  # krater-staging-env.age.
  "central-staging-krater.age".publicKeys = [
    jsp
    hem
  ];

  # Krater production's role password in patchwork_central on skein. Password
  # only. skein reads it only once hosts/weft/krater-production.nix moves
  # krater to `apps` (hosts/central-db-schema.nix). weft does not get this
  # file: the same password is in krater-env.age.
  "central-prod-krater.age".publicKeys = [
    jsp
    skein
  ];

  # The Vast.ai API key Krater staging's Compute rents with: the bare key,
  # nothing else in the file. Only Krater's worker reads it. A backup is in
  # 1Password (Patchwork Labs).
  "krater-staging-vast-key.age".publicKeys = [
    jsp
    weft
  ];

  # The Lambda API key Krater staging's Compute also rents with: the bare
  # key, nothing else in the file. Only Krater's worker reads it.
  "krater-staging-lambda-key.age".publicKeys = [
    jsp
    weft
  ];

  # The Azure service principals Krater's Compute rents with, one for each
  # Krater: JSON with tenant_id, client_id, client_secret and subscription_id.
  # Each one's role is on its own resource group alone (rg-ganymede-sandbox
  # for staging, rg-ganymede-prod for production; Krater's
  # docs/compute/azure.md). Only Krater's worker reads them.
  "krater-staging-azure.age".publicKeys = [
    jsp
    weft
  ];
  "krater-azure.age".publicKeys = [
    jsp
    weft
  ];

  # Krater's keys for its Cloudflare R2 buckets, one bucket and one key per
  # environment (krater-staging-compute, krater-production-compute, in the
  # Patchwork Labs account). Each key can read, write and list objects in its
  # own bucket and do nothing else. An env file with two lines:
  # KRATER_COMPUTE_S3_ACCESS_KEY_ID and KRATER_COMPUTE_S3_SECRET_ACCESS_KEY.
  # Staging reads its file (hosts/weft/krater.nix). Nothing reads production's
  # yet (patchworklabsorg/krater#330). To replace
  # one, make a new token in Cloudflare, edit the file, then delete the old
  # token (krater-staging-compute-r2, krater-production-compute-r2).
  "krater-staging-r2.age".publicKeys = [
    jsp
    weft
  ];
  "krater-r2.age".publicKeys = [
    jsp
    weft
  ];
  # An env file with one line, KRATER_COMPUTE_S3_ENDPOINT_URL: the S3 address of
  # that Cloudflare account, without a bucket. It is a secret only because it
  # holds the account's id and this repo is public. It is apart from the keys, so
  # that writing either needs no key that can decrypt the other.
  "krater-r2-endpoint.age".publicKeys = [
    jsp
    weft
  ];

  # Krater staging's project-secrets keys: Fernet keys, one per line, newest
  # first. Only Krater's portal reads it. Losing it loses every stored
  # project secret.
  "krater-staging-project-secrets-key.age".publicKeys = [
    jsp
    weft
  ];

  # Krater staging's partner compute sites file: JSON, in the format at the top
  # of krater/partner/sites.py in patchworklabsorg/krater. Krater's portal and
  # worker read it. Partner compute is off in staging until this file exists
  # (../hosts/weft/krater.nix says how to make it).
  "krater-staging-partner-sites.age".publicKeys = [
    jsp
    weft
  ];

  # Production's, with sites and tokens of its own (../hosts/weft/krater.nix).
  "krater-partner-sites.age".publicKeys = [
    jsp
    weft
  ];

  # When production's partner machines aren't free: the private script that
  # writes it, its config and its login, on warp only, because Krater's admins
  # have root on weft (../hosts/warp/partner-busy.nix). The Slack webhook for its
  # alert is on weft (../hosts/weft/partner-busy.nix).
  "krater-partner-busy-script.age".publicKeys = [
    jsp
    warp
  ];
  "krater-partner-busy-config.age".publicKeys = [
    jsp
    warp
  ];
  "krater-partner-busy-login.age".publicKeys = [
    jsp
    warp
  ];
  "krater-partner-busy-alert.age".publicKeys = [
    jsp
    weft
  ];

  # Production's Vast key and project-secrets keys, as for staging. Backups
  # are in 1Password (Patchwork Labs).
  "krater-vast-key.age".publicKeys = [
    jsp
    weft
  ];
  "krater-project-secrets-key.age".publicKeys = [
    jsp
    weft
  ];

  # Quilt staging (quilt-staging.patchworklabs.org on batting, RAILS_ENV=staging)
  # runtime env. bin/new-quilt-staging-secrets writes it. Same variables as
  # quilt-env.age, with staging values:
  #   RESTRICTED_DATABASE_URL=postgres://quilt:<password>@hem.wildebeest-stargazer.ts.net:5433/patchwork_central_restricted?sslmode=disable
  #     (<password> is the value in restricted-staging-quilt.age)
  #   SECRET_KEY_BASE=...    (its own, not production's)
  #   WEAVE_CLIENT_ID=...  WEAVE_CLIENT_SECRET=...  (a Weave staging app)
  #   MERCURY_API_TOKEN=...  (a Mercury SANDBOX read-only token)
  #   MERCURY_WRITE_TOKEN=   (a sandbox token; may be blank while QUILT_TOPUPS=off)
  #   QUILT_TOPUPS=off
  # MERCURY_API_BASE (the sandbox) and WEAVE_ISSUER (Weave staging) are set in
  # hosts/batting/quilt.nix and override this file.
  "quilt-staging-env.age".publicKeys = [
    jsp
    batting
  ];

  # GitHub classic PAT with read:packages only, for ghcr.io/patchworklabsorg/quilt
  # (a private package). The token only, no newline needed.
  "quilt-ghcr-token.age".publicKeys = [
    jsp
    batting
  ];

  # Stash (stash.patchworklabs.org on hank) runtime env. bin/new-stash-secrets
  # writes it. Must contain the variables in docs/deploy.md of
  # patchworklabsorg/stash:
  #   CENTRAL_DATABASE_URL=postgres://stash:<password>@skein.wildebeest-stargazer.ts.net:5432/patchwork_central?sslmode=disable
  #     (<password> is the value in central-prod-stash.age)
  #   SECRET_KEY_BASE=...
  #   STASH_HOSTS=stash.patchworklabs.org
  #   WEAVE_ISSUER=https://weave.patchworklabs.org
  #   WEAVE_CLIENT_ID=...  WEAVE_CLIENT_SECRET=...  (the Stash app in Weave)
  #   GITHUB_TOKEN=        (optional, read-only public access)
  "stash-env.age".publicKeys = [
    jsp
    hank
  ];

  # Stash staging (stash-staging.patchworklabs.org on hank, RAILS_ENV=staging)
  # runtime env. Same variables, with staging values: the password in
  # central-staging-stash.age, hem:5432, a Weave staging app. WEAVE_ISSUER
  # and STASH_HOSTS are also set in hosts/hank/stash.nix and override this file.
  "stash-staging-env.age".publicKeys = [
    jsp
    hank
  ];

  # The secret that signs Stash's events to Krater (Stash's docs/api.md,
  # "Events"), one file per environment. An env file with the same value under
  # two names, so that the two apps cannot get different values:
  #   EVENTS_KRATER_SECRET=...        (Stash signs; hosts/hank/stash.nix)
  #   KRATER_STASH_EVENTS_SECRET=...  (Krater checks; hosts/weft/krater.nix)
  # bin/new-stash-krater-events-secret writes it.
  "stash-krater-events-staging.age".publicKeys = [
    jsp
    hank
    weft
  ];
  "stash-krater-events.age".publicKeys = [
    jsp
    hank
    weft
  ];

  # Stash's role password in patchwork_central (skein) and on hem:5432.
  # Password only. hank does not get these files: the same password is in the
  # env file, so a rotation must change both files.
  "central-prod-stash.age".publicKeys = [
    jsp
    skein
  ];
  "central-staging-stash.age".publicKeys = [
    jsp
    hem
  ];

  # App role passwords in patchwork_central (skein). Password only. Add the
  # host that runs the app as a recipient when the app connects, and put the
  # same password in that app's env file.
  "central-prod-weave.age".publicKeys = [
    jsp
    skein
  ];
  # Selvage's role password in patchwork_central (skein). Password only.
  # twill does not get this file: the same password is in selvage-env.age, so
  # a rotation must change both files.
  "central-prod-selvage.age".publicKeys = [
    jsp
    skein
  ];

  # Quilt's role password in patchwork_central_restricted (seam). Password
  # only. batting does not get this file: the same password is in
  # quilt-env.age.
  "restricted-prod-quilt.age".publicKeys = [
    jsp
    seam
  ];

  # Selvage's role password in patchwork_central_restricted (seam). Password
  # only. bin/new-selvage-secrets production writes it. twill does not get this file: the
  # same password is in selvage-env.age, so a rotation must change both files.
  "restricted-prod-selvage.age".publicKeys = [
    jsp
    seam
  ];

  # Selvage (selvage.patchworklabs.org on twill) runtime env.
  # bin/new-selvage-secrets production writes it. Must contain:
  #   CENTRAL_DATABASE_URL=postgres://selvage:<password>@skein.wildebeest-stargazer.ts.net:5432/patchwork_central?sslmode=disable
  #     (<password> is the value in central-prod-selvage.age)
  #   RESTRICTED_DATABASE_URL=postgres://selvage:<password>@seam.wildebeest-stargazer.ts.net:5432/patchwork_central_restricted?sslmode=disable
  #     (<password> is the value in restricted-prod-selvage.age)
  #   SECRET_KEY_BASE=...
  #   SLACK_SIGNING_SECRET=...  SLACK_BOT_TOKEN=xoxb-...
  #   SLACK_ADMIN_TOKEN=xoxp-...
  #   SLACK_BROWSER_TOKEN=xoxc-...  SLACK_BROWSER_COOKIE=xoxd-...  (optional;
  #     emojibot-env.age has a copy, so change both)
  #   WEAVE_ISSUER=https://weave.patchworklabs.org
  #   WEAVE_CLIENT_ID=...  WEAVE_CLIENT_SECRET=...  (the Selvage app in Weave)
  #   SELVAGE_AUDIT_CHANNEL=...
  "selvage-env.age".publicKeys = [
    jsp
    twill
  ];

  # GitHub classic PAT with read:packages only, for
  # ghcr.io/patchworklabsorg/selvage while the package is private. The same
  # pwlbot token as quilt-ghcr-token.age.
  "selvage-ghcr-token.age".publicKeys = [
    jsp
    twill
  ];

  # Selvage staging (selvage-staging.patchworklabs.org on twill,
  # RAILS_ENV=staging) runtime env. bin/new-selvage-secrets staging writes it.
  # Same keys as selvage-env.age, with staging values:
  #   CENTRAL_DATABASE_URL=postgres://selvage:<password>@hem.wildebeest-stargazer.ts.net:5432/patchwork_central?sslmode=disable
  #     (<password> is the value in central-staging-selvage.age)
  #   RESTRICTED_DATABASE_URL=postgres://selvage:<password>@hem.wildebeest-stargazer.ts.net:5433/patchwork_central_restricted?sslmode=disable
  #     (<password> is the value in restricted-staging-selvage.age)
  #   SECRET_KEY_BASE=...  (its own, not production's)
  #   SLACK_*=...  (the staging Slack app in the staging workspace)
  #   WEAVE_CLIENT_ID=...  WEAVE_CLIENT_SECRET=...  (a Weave staging app)
  #   SELVAGE_AUDIT_CHANNEL=...  (a channel in the staging workspace)
  # WEAVE_ISSUER and SELVAGE_HOSTS are set in hosts/twill/selvage.nix and
  # override this file.
  "selvage-staging-env.age".publicKeys = [
    jsp
    twill
  ];

  # Emojibot (emojibot.patchworklabs.org on warp) runtime env. Must contain:
  #   SLACK_SIGNING_SECRET=...  SLACK_BOT_TOKEN=xoxb-...  (the Emojibot Slack app)
  #   SLACK_BOT_USER_TOKEN=xoxc-...  SLACK_COOKIE="d=xoxd-..."
  #     (the browser session of selvage-env.age: SLACK_BROWSER_TOKEN, and "d=" and
  #     SLACK_BROWSER_COOKIE. A new session must go in both files)
  "emojibot-env.age".publicKeys = [
    jsp
    warp
  ];

  # Quilt's role password in patchwork_central_restricted on hem:5433 (the
  # restricted staging cluster). Password only. hem decrypts it into the
  # restricted-staging container (hosts/hem/configuration.nix). batting does
  # not get this file: the same password is in quilt-staging-env.age, so a
  # rotation must change both files.
  "restricted-staging-quilt.age".publicKeys = [
    jsp
    hem
  ];

  # Selvage's role password in patchwork_central_restricted on hem:5433.
  # Password only. bin/new-selvage-secrets staging writes it. hem decrypts it
  # into the restricted-staging container. twill does not get this file: the
  # same password is in selvage-staging-env.age, so a rotation must change
  # both files.
  "restricted-staging-selvage.age".publicKeys = [
    jsp
    hem
  ];

  # App role passwords in patchwork_central on hem:5432 (the central staging
  # cluster). Password only. hem decrypts them into the central-staging
  # container. Add the host that runs the app when the app connects.
  "central-staging-weave.age".publicKeys = [
    jsp
    hem
  ];
  "central-staging-selvage.age".publicKeys = [
    jsp
    hem
  ];

  # svc-lnx-join password only (modules/ad-join, ansible/sync-join-password.yml).
  # Add each lab host key after its install, then `agenix -r`.
  "ad-join.age".publicKeys = [
    jsp
    skein
    seam
    warp
    hem
    batting
    weft
    hank
    twill
  ];

  # Slack incoming-webhook URL (alone on one line) for alastor's
  # krater-edge-ping alert (hosts/alastor/edge.nix): posts when Krater stops
  # answering alastor and when it's back. The alert is on once this file is
  # committed.
  "krater-edge-alert.age".publicKeys = [
    jsp
    alastor
  ];
}
