# Krater on weft: staging and production, with their settings and agenix
# secrets. nginx on weft (./configuration.nix) fronts the ports, and alastor
# routes the public names here over the tailnet (nixosModules.edge-alastor).
# Staging and production both run. ./krater-production.nix is production's
# one switch.
#
# Staging follows the Patchwork staging standard: its own database (the
# `krater` schema in patchwork_central on hem:5432), Weave staging for sign-in,
# and its own hostnames. Krater Compute rents on Vast with staging's own key.
# KRATER_ENV is `production` here, which only turns on Krater's production
# checks. KRATER_STAGING turns on the hazard-stripe frame and the STAGING tab,
# the same as Weave and Quilt staging (needs patchworklabsorg/krater with
# that setting; an older build ignores it).
#
# Network: the containers are on the `krater` bridge network. weft reaches
# hem.wildebeest-stargazer.ts.net:5432 over the tailnet, through the
# tag:patchwork-krater grant in jaspermayone/infra tailscale/policy.hujson.
# weft has no MagicDNS, so `extraHosts` gives the containers hem's tailnet
# address.
#
# Staging's Slack values come from a separate Slack app in a test workspace,
# never from the real Patchwork workspace. The deploy order for an instance
# is in README.md, "Krater on weft"; Krater's own checklist is in its
# docs/dev/production.md.
#
# Krater Compute is on in staging with its own Vast key in
# secrets/krater-staging-vast-key.age (Krater's docs/compute/README.md). To
# turn it off, set compute.enable = false; keep the secrets. Staging also
# rents on Lambda with secrets/krater-staging-lambda-key.age (Krater's
# docs/compute/lambda.md); compute.lambda.enable = false turns only that off.
#
# Azure: staging rents CPU machines and builds definition files there, in the
# resource group rg-ganymede-sandbox, once secrets/krater-staging-azure.age
# exists (Krater's docs/compute/azure.md). The secret is the service
# principal's JSON login; its role is on that group alone. Production's login
# is secrets/krater-azure.age (rg-ganymede-prod); it is declared, but
# production's compute.azure stays off until staging's test passes and
# Krater's `production` branch has patchworklabsorg/krater#359. Set Azure's
# transfer price cap on each Krater's /admin/compute first. To turn it off,
# set compute.azure.enable = false once nothing of Krater's is left in the
# group: only the worker's listings delete what a destroyed machine leaves.
#
# Partner compute, and jobs from a team's definition file, turn on in staging
# once secrets/krater-staging-partner-sites.age exists (Krater's
# docs/compute/partner.md and definition-files.md). The secret is the sites
# file, JSON. This repo is public: never name a partner, a site or its code
# here. To make it:
#   1. In a Krater checkout: uv run python -m krater.partner.sites new
#      It prints a site's entry and its agent token. Keep the token in
#      1Password; only the site's agents get it.
#   2. nix develop, then
#      cd secrets && agenix -e krater-staging-partner-sites.age
#      Write {"sites": [<the entry>]}, with the site's timezone and windows.
#   3. git add the file, commit and merge.
# After each edit, check on weft that `systemctl status krater-web` is good. A
# deploy with an error in the file stops there, but a worker that restarts for
# another reason reads the bad file, and Krater then takes its jobs as gone.
# To turn both off, delete the .age file once no partner job runs. After the
# deploy, run `sudo rm /run/krater/partner-sites.json` on weft: agenix leaves a
# `symlink = false` file behind. To end one site, give its entry "ended": true.
#
# Production has the same switch: secrets/krater-partner-sites.age, with
# entries and tokens of its own, and never staging's. An agent works for one
# Krater, so a machine moves to production with a new krater_url and token.
# Krater's `production` branch must have partner compute before that file is
# merged: an older release has no `krater.partner`, and its settings check
# then stops each new deploy (the running one goes on). To turn it off, delete
# the file once no partner job runs, and then /run/krater-prod/partner-sites.json.
#
# Project secrets (a member's HF_TOKEN for their jobs) need
# secrets/krater-staging-project-secrets-key.age: one Fernet key per line,
# newest first. Make one with
#   python -c "from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())"
# Back it up with the other agenix secrets: losing it loses every stored
# project secret.
#
# Production is patchwork.services.krater-production: names krater-prod-*, ports
# 3012/3013, the `krater` schema in patchwork_central on skein, Weave production.
{ config, lib, ... }:
let
  # Staging: Weave staging (https://weave-staging.patchworklabs.org). The client
  # id of Krater's app there (redirect URI
  # https://krater-staging.patchworklabs.org/auth/callback). Not secret.
  stagingWeaveIssuer = "https://weave-staging.patchworklabs.org";
  stagingWeaveClientId = "vTt8nTKFw7Qau8S2aBfhXrBQuCi1PbduyF0x6sH5QJo";

  # Production: Weave production (https://weave.patchworklabs.org). The client
  # id of Krater's app there (redirect URI
  # https://krater.patchworklabs.org/auth/callback). Not secret. Setting it does
  # not turn production on: ./krater-production.nix does.
  productionWeaveIssuer = "https://weave.patchworklabs.org";
  productionWeaveClientId = "GwmIPZenHuqRjUjawfJyDYceEcdXDJibTbmEEkuRJDU";

  envFile = ../../secrets/krater-staging-env.age;
  enable = stagingWeaveClientId != "" && builtins.pathExists envFile;
  # The secrets that sign Stash's events to Krater, one for each environment.
  # hank loads the same files (../hank/stash.nix).
  stashEventsFile = ../../secrets/stash-krater-events-staging.age;
  prodStashEventsFile = ../../secrets/stash-krater-events.age;
  # Staging's R2 bucket for compute files: its login and its address (secrets.nix).
  r2File = ../../secrets/krater-staging-r2.age;
  # The account's address is the same for both; production has its own login.
  r2EndpointFile = ../../secrets/krater-r2-endpoint.age;
  prodR2File = ../../secrets/krater-r2.age;
  # Partner compute's sites file (see the comment at the top).
  partnerSitesFile = ../../secrets/krater-staging-partner-sites.age;
  hasPartnerSites = builtins.pathExists partnerSitesFile;
  # Azure's logins (see the comment at the top).
  azureFile = ../../secrets/krater-staging-azure.age;
  hasAzure = builtins.pathExists azureFile;

  production = import ./krater-production.nix;
  prodEnvFile = ../../secrets/krater-env.age;
  prodEnable = production.enable;
  # Production's partner sites file (see the comment at the top).
  prodPartnerSitesFile = ../../secrets/krater-partner-sites.age;
  hasProdPartnerSites = prodEnable && builtins.pathExists prodPartnerSitesFile;
  prodAzureFile = ../../secrets/krater-azure.age;
  hasProdAzure = prodEnable && builtins.pathExists prodAzureFile;

  # The proxies that each append one address to X-Forwarded-For: Cloudflare
  # (the client), Traefik on alastor (Cloudflare's edge) and nginx on weft
  # (alastor's tailnet address). Krater sees "client, cf_ip, alastor_ip" and
  # takes the third address from the right as the client. nginx on weft
  # does no real_ip rewrite (./configuration.nix), so the chain stays whole.
  trustedProxyCount = "3";
in
{
  imports = [ ../../modules/krater ];

  # Recipients are in ../../secrets/secrets.nix (jsp + weft's host key).
  age.secrets = lib.mkMerge [
    (lib.mkIf prodEnable {
      krater-env = {
        file = prodEnvFile;
        mode = "400";
      };
      krater-project-secrets-key = {
        file = ../../secrets/krater-project-secrets-key.age;
        mode = "400";
      };
      krater-vast-key = {
        file = ../../secrets/krater-vast-key.age;
        mode = "400";
      };
      stash-krater-events = {
        file = prodStashEventsFile;
        mode = "400";
      };
      # Production's R2 login (secrets.nix).
      krater-r2 = {
        file = prodR2File;
        mode = "400";
      };
    })
    # Both read the account's address, so it is declared once for either.
    (lib.mkIf (prodEnable || builtins.pathExists envFile) {
      krater-r2-endpoint = {
        file = r2EndpointFile;
        mode = "400";
      };
    })
    (lib.mkIf (builtins.pathExists envFile) {
      krater-staging-env = {
        file = envFile;
        mode = "400";
      };
      krater-staging-project-secrets-key = {
        file = ../../secrets/krater-staging-project-secrets-key.age;
        mode = "400";
      };
      krater-staging-vast-key = {
        file = ../../secrets/krater-staging-vast-key.age;
        mode = "400";
      };
      krater-staging-lambda-key = {
        file = ../../secrets/krater-staging-lambda-key.age;
        mode = "400";
      };
      stash-krater-events-staging = {
        file = stashEventsFile;
        mode = "400";
      };
      krater-staging-r2 = {
        file = r2File;
        mode = "400";
      };
    })
    (lib.mkIf hasProdPartnerSites {
      # As staging's, below.
      krater-partner-sites = {
        file = prodPartnerSitesFile;
        path = "/run/krater-prod/partner-sites.json";
        symlink = false;
        owner = "999";
        mode = "400";
      };
    })
    (lib.mkIf hasAzure {
      # As the partner sites file, below: mounted in the worker, so a real file
      # that uid 999 owns, in /run/krater.
      krater-staging-azure = {
        file = azureFile;
        path = "/run/krater/azure-credentials.json";
        symlink = false;
        owner = "999";
        mode = "400";
      };
    })
    (lib.mkIf hasProdAzure {
      krater-azure = {
        file = prodAzureFile;
        path = "/run/krater-prod/azure-credentials.json";
        symlink = false;
        owner = "999";
        mode = "400";
      };
    })
    (lib.mkIf hasPartnerSites {
      # Mounted in Krater's containers, so it belongs to the image's user (uid
      # 999), and is a real file at a fixed path, not the usual /run/agenix
      # symlink, whose target changes on each activation. Only root can enter
      # /run/krater (krater-run-dir, below).
      krater-staging-partner-sites = {
        file = partnerSitesFile;
        path = "/run/krater/partner-sites.json";
        symlink = false;
        owner = "999";
        mode = "400";
      };
    })
  ];

  # agenix would make /run/krater 0755 after a reboot, and it stays so until a
  # Krater unit starts. Make it root's own before agenix writes the sites file.
  # The same for production's.
  system.activationScripts = lib.mkMerge [
    (lib.mkIf (hasPartnerSites || hasAzure) {
      krater-run-dir = {
        text = "install -d -m 0700 -o root -g root /run/krater";
        deps = [ "specialfs" ];
      };
      agenixInstall.deps = [ "krater-run-dir" ];
    })
    (lib.mkIf (hasProdPartnerSites || hasProdAzure) {
      krater-prod-run-dir = {
        text = "install -d -m 0700 -o root -g root /run/krater-prod";
        deps = [ "specialfs" ];
      };
      agenixInstall.deps = [ "krater-prod-run-dir" ];
    })
  ];

  # The units read their env file only when they start, and the file's path
  # never changes, so a new secret alone restarts nothing. Restart them when
  # the encrypted file changes, so an `agenix -e` reaches Krater on the next
  # switch. The trigger is the file's hash, not its path: the path is inside
  # the flake's source, which changes on every commit. The worker is partOf
  # the web unit, and web requires storage, so a storage restart covers both.
  systemd.services = lib.mkMerge [
    (lib.mkIf config.patchwork.services.krater-production.enable (
      let
        # The env file and the key files: a new Vast key or Fernet key must
        # reach the units too.
        hash = builtins.hashString "sha256" (
          lib.concatMapStrings (builtins.hashFile "sha256") [
            prodEnvFile
            ../../secrets/krater-project-secrets-key.age
            ../../secrets/krater-vast-key.age
          ]
        );
      in
      {
        krater-prod-storage.restartTriggers = [ hash ];
        # A new partner sites file replaces the portal and the worker, as on
        # staging. Storage stays up.
        krater-prod-web.restartTriggers = [
          hash
          (builtins.hashFile "sha256" prodStashEventsFile)
          # These replace the worker too, which also reads the R2 login and address.
          (builtins.hashFile "sha256" prodR2File)
          (builtins.hashFile "sha256" r2EndpointFile)
        ]
        ++ lib.optional hasProdPartnerSites (builtins.hashFile "sha256" prodPartnerSitesFile);
        # A running worker keeps the old login file: a new one restarts it.
        krater-prod-worker.restartTriggers = [
          hash
        ]
        ++ lib.optional hasProdAzure (builtins.hashFile "sha256" prodAzureFile);
      }
    ))
    (lib.mkIf config.patchwork.services.krater.enable (
      let
        # The env file and the key files: a new Vast key or Fernet key must
        # reach the units too.
        hash = builtins.hashString "sha256" (
          lib.concatMapStrings (builtins.hashFile "sha256") [
            envFile
            ../../secrets/krater-staging-project-secrets-key.age
            ../../secrets/krater-staging-vast-key.age
            ../../secrets/krater-staging-lambda-key.age
          ]
        );
      in
      {
        krater-storage.restartTriggers = [ hash ];
        # Only the portal reads the Stash events secret. A new one replaces its
        # container and restarts the worker (blue/green). Storage stays up.
        krater-web.restartTriggers = [
          hash
          (builtins.hashFile "sha256" stashEventsFile)
          # These replace the worker too, which also reads the R2 login and address.
          (builtins.hashFile "sha256" r2File)
          (builtins.hashFile "sha256" r2EndpointFile)
        ]
        # The same for the partner sites file: a running container keeps the
        # old one, and krater-web replaces both the portal and the worker.
        ++ lib.optional hasPartnerSites (builtins.hashFile "sha256" partnerSitesFile);
        # A running worker keeps the old login file: a new one restarts it.
        krater-worker.restartTriggers = [
          hash
        ]
        ++ lib.optional hasAzure (builtins.hashFile "sha256" azureFile);
      }
    ))
  ];

  patchwork.services.krater = {
    inherit enable;
    # agenix's default path for the secret above.
    environmentFile = "/run/agenix/krater-staging-env";

    # Fallback build; deploys write /var/lib/krater/source-rev instead. A
    # commit on Krater's main (2026-10-22, after patchworklabsorg/krater#9).
    rev = "b081a132fe1e6c2b8d998f45a65e507745052300";

    # One level under patchworklabs.org: the records are proxied through
    # Cloudflare, whose edge certificate covers only one subdomain level.
    # Added by a PR to patchworklabsorg/dns, like weave-staging's.
    domain = "krater-staging.patchworklabs.org";
    storage.domain = "krater-staging-storage.patchworklabs.org";
    # weft's disk holds the system, two SeaweedFS stores (staging and
    # production), two image repositories (krater, krater-prod) and the shared
    # BuildKit cache. Staging's store gets at most 150 volumes of 1 GB, for the
    # checkpoints of tests on several machines; production's gets 250 (below).
    # Together they leave 100 GB of the 500 GB disk for the rest. Once a store
    # has all its volumes and they are full, every upload to it fails with a
    # 500. SeaweedFS gives each bucket 7 volumes on its first write, so never
    # go below 16 for the two buckets. Cloudflare in front of alastor caps each
    # request body at 100 MB, so one upload through the public hostname cannot
    # be larger than that.
    storage.maxVolumes = 150;

    # Krater Compute (see the comment at the top), with staging's own Vast key,
    # not production's, for Adam's test runs. The label prefix must be unique
    # to this deployment on the Vast account.
    compute.enable = true;
    compute.labelPrefix = "krater-staging-";
    compute.vastKeyFile = config.age.secrets.krater-staging-vast-key.path;
    # Lambda too, for Adam's test runs: the Ganymede Lambda account (a $500
    # credit grant). The SSH key is only there because Lambda's launch needs
    # one; nobody holds its private half. Labels share the prefix above, so
    # no other deployment on that Lambda account may use it either.
    compute.lambda = {
      enable = true;
      keyFile = config.age.secrets.krater-staging-lambda-key.path;
      sshKeyName = "krater-staging";
    };
    # Azure too (see the comment at the top): CPU jobs, and the machines that
    # build teams' definition files, in staging's own resource group. Labels
    # share the prefix above; builds' start with `build-`.
    compute.azure = lib.mkIf hasAzure {
      enable = true;
      credentialsFile = config.age.secrets.krater-staging-azure.path;
      resourceGroup = "rg-ganymede-sandbox";
      builds = hasPartnerSites;
    };
    # Partner compute, once its secret exists. Definition files wait for it
    # too: they need a provider that runs SIF files.
    compute.partnerSitesFile =
      if hasPartnerSites then config.age.secrets.krater-staging-partner-sites.path else null;
    compute.definitionFiles = hasPartnerSites;
    # A backup is in 1Password (Patchwork Labs, "Krater staging Fernet key").
    projectSecretsKeyFile = config.age.secrets.krater-staging-project-secrets-key.path;

    # KRATER_STASH_EVENTS_SECRET, for POST /stash/events. Without it, Krater
    # answers 404 there. A Krater build that does not know it ignores it.
    webEnvironmentFiles = [ config.age.secrets.stash-krater-events-staging.path ];
    # The login of the R2 bucket, and KRATER_COMPUTE_S3_ENDPOINT_URL. The address
    # is in the secret because it holds the Cloudflare account's id. Without it
    # Krater refuses to start with the KRATER_COMPUTE_S3_* settings below.
    extraEnvironmentFiles = [
      config.age.secrets.krater-staging-r2.path
      config.age.secrets.krater-r2-endpoint.path
    ];

    # Cloudflare, Traefik on alastor and nginx on weft (see trustedProxyCount).
    extraEnv = {
      KRATER_TRUSTED_PROXY_COUNT = trustedProxyCount;
      KRATER_STAGING = "true";
      # alastor requests /healthz/edge every minute (krater-edge-ping in
      # ../alastor/edge.nix). With this on, Krater counts a missing or stale
      # ping as its own network being down: it holds what it would do about
      # silent runners and alerts admins (patchworklabsorg/krater#84).
      KRATER_EDGE_PING_EXPECTED = "true";
      # Krater sends its events to Quilt staging. Never set it to production
      # Quilt: staging events would land in the real books. Quilt staging
      # takes them only while its ganymede patch has stagingWeaveClientId as
      # its Weave client id; until then they wait in Krater's quilt_outbox.
      KRATER_QUILT_URL = "https://quilt-staging.patchworklabs.org";
      # Krater sends submission URLs to Stash staging to archive. Never set it
      # to production Stash. Stash takes them only while Krater's Weave app
      # allows the `stash` scope; until then they wait in stash_archives.
      KRATER_STASH_URL = "https://stash-staging.patchworklabs.org";
      # The jobs' files move from SeaweedFS to R2 (Krater's docs/dev/r2.md,
      # patchworklabsorg/krater#330). MOVE says which of the two Krater writes
      # to: "old" (SeaweedFS) until the files are copied, then "new" (R2).
      # When the move is finished, remove MOVE and OLD_BUCKET.
      KRATER_COMPUTE_S3_MOVE = "new";
      KRATER_COMPUTE_S3_OLD_BUCKET = "krater-compute";
      KRATER_COMPUTE_S3_BUCKET = "krater-staging-compute";
      # The most that may be stored there, in GB: a limit on the cost.
      KRATER_COMPUTE_S3_CAPACITY_GB = "300";
      # Job images don't move. They stay in the old bucket on SeaweedFS, so
      # don't delete it after the move.
      KRATER_COMPUTE_IMAGE_S3_BUCKET = "krater-compute";
      # As in production, below. Here it follows the jobs' files to R2.
      KRATER_RESULT_ARCHIVE_ENABLED = "true";
    }
    // lib.optionalAttrs hasPartnerSites {
      # SIFs share the 150 volumes above with the jobs' checkpoints and outputs.
      # Krater stores an image only while the store stays under 30% (45 GB),
      # so images can't use up the volumes of the compute bucket. It counts for
      # models on R2 too: none is fetched once R2 holds 30% of its size above.
      KRATER_COMPUTE_IMAGE_RESERVE_PERCENT = "70";
      # Teams may upload their own SIF files, which nobody scans (Krater's
      # docs/compute/sif-uploads.md, "Without scans"). Only a project that an
      # admin allows it, and only on providers that run SIFs, in the sandbox.
      KRATER_COMPUTE_SIF_UPLOADS_UNSCANNED = "true";
    };

    # weft has no MagicDNS. KRATER_DATABASE_URL names hem by its tailnet name
    # (bin/new-krater-secrets staging). If hem joins the tailnet again, its
    # address changes: update it here and the pw-hem alias in
    # jaspermayone/infra tailscale/policy.hujson.
    extraHosts."hem.wildebeest-stargazer.ts.net" = "100.67.124.123";

    weave = {
      # Exactly the `issuer` in Weave staging's discovery document.
      issuer = stagingWeaveIssuer;
      clientId = stagingWeaveClientId;
      # The `krater` CLI's public Weave app (Krater's docs/compute/cli.md).
      # Empty keeps the CLI's API off.
      cliClientId = "C1Z8WVdKDknqOARIXAuyqAvTlg0BM9EgGZVQThB2luA";
    };

    # Staging deploys each commit on Krater's main after its CI passes
    # (krater-follow, every 5 minutes). weft pulls, so GitHub needs no way in
    # to the lab. `journalctl -u krater-follow` shows what it did. To run
    # another commit for a while: `touch /var/lib/krater/follow-hold`, then
    # deploy as in the README. Production follows its own branch, below.
    follow.branch = "main";

    # CI (krater repo, .github/workflows/deploy.yml) joins the tailnet as
    # tag:ci-krater and SSHes as krater-deploy to sshd on 2222 (Tailscale SSH
    # on 22 does not take keys). It deploys each main commit that passes CI.
    # The key may only run the deploy command (modules/krater/instance.nix).
    # Private key is KRATER_DEPLOY_SSH_KEY in the krater repo's `staging`
    # environment.
    deployAuthorizedKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKC+mqvF2BF2QkxeRlf5LSOmtw9Mke9JBUVu8P68h0/B github-actions-krater-deploy"
    ];

    # alastor's Traefik routes here (nixosModules.edge-alastor), so no Traefik
    # on weft.
    traefik.enable = false;

    # Deploys with no gap: each release starts beside the running one (blue on
    # 3010, green on 3020) and nginx switches once it answers /healthz
    # (modules/krater, "Blue/green portal").
    blueGreen.enable = true;

    # The gateway for shells in running jobs (Krater's docs/compute/shell.md),
    # on 127.0.0.1:3014. nginx on weft sends it /shell/v1/connect and
    # /runner/v1/shell on the portal's name (./configuration.nix), so it needs
    # no DNS record, route on alastor or secret. Running it turns no shell on:
    # that also needs agent 1.8.0 on the machine, `"shells": true` for its
    # site in the partner sites file, and an admin's switch on /admin/compute.
    # Staging only, for now.
    shellGateway.enable = true;
  };

  patchwork.services.krater-production = {
    enable = prodEnable;
    environmentFile = "/run/agenix/krater-env";

    # Fallback build; krater-prod-follow writes /var/lib/krater-prod/source-rev
    # instead. Production's first build: Krater's main on 2026-11-03, after
    # staging passed the whole flow live.
    rev = "9673bbee867ae33c9743b9565b0b5004cd44f194";

    # Production deploys the head of Krater's `production` branch
    # (krater-prod-follow, every 5 minutes). To ship, move the branch to a
    # commit of main that staging already runs:
    #   git push origin <sha>:production
    # It deploys only a commit that is on main and whose CI passed. It waits
    # until /healthz and /healthz/worker answer 200, and starts the old
    # version again if they don't.
    # To undo a change, revert its code on main and ship the revert, but keep
    # its migration files: the database stays at the newer migration. An older
    # release starts on a newer database without migrating (krater-prod-web
    # logs it), which works because Krater's migrations only add.
    # `journalctl -u krater-prod-follow` shows what it did. To stop it for a
    # while: `touch /var/lib/krater-prod/follow-hold`.
    follow.branch = "production";
    follow.ancestorOf = "main";

    # Deploys with no gap, as on staging: blue on 3012, green on 3022.
    blueGreen.enable = true;

    # Before each deploy, krater-prod-follow dumps the `krater` schema to
    # /var/lib/krater-prod/backups on weft (the last 14). A failed dump stops
    # the deploy. By hand: `systemctl start krater-prod-backup`.
    backup.beforeDeploy = true;

    domain = "krater.patchworklabs.org";
    storage.domain = "krater-storage.patchworklabs.org";
    # At most 250 volumes of 1 GB: room for a few projects' whole default
    # storage quota (50 GB) of checkpoints and outputs, plus gallery images. It
    # was 50, and one project filled it (2026-12). weft's root filesystem must
    # hold both stores at their limits and 100 GB for the rest (`df -h /`):
    # grow the disk before either number.
    storage.maxVolumes = 250;

    # Compute rents on Vast with production's own key, not staging's. The
    # scheduler destroys any instance under this prefix that it does not know,
    # so no other machine may use it.
    compute.enable = true;
    compute.labelPrefix = "krater-prod-";
    compute.vastKeyFile = config.age.secrets.krater-vast-key.path;
    # Partner compute and teams' definition files, once the secret exists.
    # Images, models and definition files' SIFs share the 250 volumes above
    # with checkpoints and outputs. Krater stores no more of them once the
    # store is at 70% (175 GB, KRATER_COMPUTE_IMAGE_RESERVE_PERCENT below), and
    # models get at most 50% (125 GB), so that two 60 GB models fit. That
    # leaves 75 GB for checkpoints and outputs; R2 is the way to more.
    compute.partnerSitesFile =
      if hasProdPartnerSites then config.age.secrets.krater-partner-sites.path else null;
    compute.definitionFiles = hasProdPartnerSites;
    # Azure, in production's own resource group, once staging's test passes
    # (see the comment at the top): set enable = true then.
    compute.azure = lib.mkIf hasProdAzure {
      enable = false;
      credentialsFile = config.age.secrets.krater-azure.path;
      resourceGroup = "rg-ganymede-prod";
      builds = false;
    };
    # Fernet keys for project secrets, one per line, newest first. A backup is
    # in 1Password (Patchwork Labs, "Krater production Fernet key").
    projectSecretsKeyFile = config.age.secrets.krater-project-secrets-key.path;

    # KRATER_STASH_EVENTS_SECRET, as on staging, with production's own value.
    webEnvironmentFiles = [ config.age.secrets.stash-krater-events.path ];
    # Production's R2 login and KRATER_COMPUTE_S3_ENDPOINT_URL, as on staging.
    extraEnvironmentFiles = [
      config.age.secrets.krater-r2.path
      config.age.secrets.krater-r2-endpoint.path
    ];

    # The Ganymede Review app in the Patchwork workspace. Channel ids aren't
    # secret; the bot token and signing secret are in krater-env.age.
    slackFeedChannelId = "C0CF4UKJ9EY";

    extraEnv = {
      KRATER_TRUSTED_PROXY_COUNT = trustedProxyCount;
      # Krater production sends its events to Quilt production. Quilt takes
      # them only while its ganymede patch has productionWeaveClientId as its
      # Weave client id and Krater's Weave app allows the `quilt` scope.
      # Until then they wait in Krater's quilt_outbox and retry.
      KRATER_QUILT_URL = "https://quilt.patchworklabs.org";
      # Krater production sends submission URLs to Stash production to
      # archive. Stash takes them only while Krater's Weave app allows the
      # `stash` scope. Until then they wait in stash_archives and retry.
      KRATER_STASH_URL = "https://stash.patchworklabs.org";
      # alastor requests /healthz/edge every minute while production's routes
      # are on (krater-edge-ping in ../alastor/edge.nix). With this on, a
      # missing or stale ping holds what Krater would do about silent runners
      # and alerts admins (patchworklabsorg/krater#84).
      KRATER_EDGE_PING_EXPECTED = "true";
      # Keep a completed project's outputs, checkpoints and logs for Krater's
      # admins when its files are deleted (Krater's docs/compute/result-archive.md).
      # It covers projects completed from now on. It is in the compute bucket,
      # with no backup, and only grows: with the other files there, it can reach
      # the 150 GB where Krater stores no more images (above) before the storage
      # alert opens. While it is on, Krater also keeps the old --code folders of
      # real runs in every project.
      KRATER_RESULT_ARCHIVE_ENABLED = "true";
      # The jobs' files move from SeaweedFS to R2, as on staging above: "old"
      # until the copy is complete, then "new". When the move is finished,
      # remove MOVE and OLD_BUCKET. Images, definition files' SIFs and the
      # gallery stay on SeaweedFS, so don't delete the old bucket.
      KRATER_COMPUTE_S3_MOVE = "new";
      KRATER_COMPUTE_S3_OLD_BUCKET = "krater-compute";
      KRATER_COMPUTE_S3_BUCKET = "krater-production-compute";
      # The most that may be stored there, in GB: a limit on the cost.
      KRATER_COMPUTE_S3_CAPACITY_GB = "1000";
      KRATER_COMPUTE_IMAGE_S3_BUCKET = "krater-compute";
      # See compute.partnerSitesFile above: images and models may fill the
      # store up to 70%, and models up to 50% of it (Krater's defaults: 60, 40).
      KRATER_COMPUTE_IMAGE_RESERVE_PERCENT = "30";
      KRATER_COMPUTE_MODEL_STORE_PERCENT = "50";
      # Private channel for the worker's admin alerts.
      KRATER_SLACK_ALERTS_CHANNEL_ID = "C0CF352PB17";
      # Accounts Krater adds to every project and reviewer channel: the
      # Selvage bot and the Selvage Admin account. User ids aren't secret.
      KRATER_SLACK_EXTRA_MEMBER_IDS = "U0CHBSK8NG2,U0CUN5PC1T5";
    };

    # weft has no MagicDNS. KRATER_DATABASE_URL in krater-env.age names skein
    # by its tailnet name (bin/new-krater-secrets production). Keep this in
    # step with the pw-skein alias in jaspermayone/infra tailscale/policy.hujson.
    extraHosts."skein.wildebeest-stargazer.ts.net" = "100.109.223.51";

    weave = {
      issuer = productionWeaveIssuer;
      clientId = productionWeaveClientId;
      cliClientId = "xp1VXxTDi-rsRWe9PMrmx75CJn3pOryT3j4RlyKzvnc";
    };

    traefik.enable = false;
  };
}
