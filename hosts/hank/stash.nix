# Stash on hank: the instance settings and the agenix secrets. nginx on hank
# (./configuration.nix) fronts the ports, and alastor routes the public names
# here over the tailnet (nixosModules.edge-alastor).
#
# Network: the containers use the host network, and hank reaches
# skein.wildebeest-stargazer.ts.net:5432 (production) and
# hem.wildebeest-stargazer.ts.net:5432 (staging) over the tailnet, through
# the tag:patchwork-stash grants in jaspermayone/infra tailscale/policy.hujson.
#
# Before Stash runs:
#   - secrets/stash-env.age (jsp + hank) and secrets/central-prod-stash.age
#     (jsp + skein): `bin/new-stash-secrets production`, then deploy skein so
#     the stash role gets its password. The same for staging with hem.
#   - Stash's app in Weave (redirect URI https://stash.patchworklabs.org/auth/callback,
#     scopes openid profile email roles, plus introspect; app roles viewer,
#     archivist, admin). Fill WEAVE_CLIENT_ID and WEAVE_CLIENT_SECRET into the
#     env file: `cd secrets && agenix -e stash-env.age`.
#   - Weave has the `stash` scope, and Krater's app may request it.
#   - DNS for the two hostnames, proxied to alastor (patchworklabsorg/dns).
{ config, ... }:
{
  imports = [ ../../modules/stash ];

  # Recipients are in ../../secrets/secrets.nix (jsp + hank's host key).
  age.secrets = {
    stash-env = {
      file = ../../secrets/stash-env.age;
      mode = "400";
    };
    stash-staging-env = {
      file = ../../secrets/stash-staging-env.age;
      mode = "400";
    };
    # EVENTS_KRATER_SECRET, one file for each environment. weft loads the same
    # files (../weft/krater.nix).
    stash-krater-events = {
      file = ../../secrets/stash-krater-events.age;
      mode = "400";
    };
    stash-krater-events-staging = {
      file = ../../secrets/stash-krater-events-staging.age;
      mode = "400";
    };
  };

  # The containers read their env file only when they start, and the file's
  # path never changes, so a new secret alone restarts nothing. Restart the
  # units when the encrypted file changes, so an `agenix -e` reaches Stash on
  # the next switch. The trigger is the file's hash, not its path: the path is
  # inside the flake's source, which changes on every commit. The worker is
  # partOf the web unit, so the web trigger covers it too.
  systemd.services =
    let
      prod = builtins.hashFile "sha256" ../../secrets/stash-env.age;
      prodEvents = builtins.hashFile "sha256" ../../secrets/stash-krater-events.age;
      staging = builtins.hashFile "sha256" ../../secrets/stash-staging-env.age;
      stagingEvents = builtins.hashFile "sha256" ../../secrets/stash-krater-events-staging.age;
    in
    {
      stash-web.restartTriggers = [
        prod
        prodEvents
      ];
      stash-worker.restartTriggers = [
        prod
        prodEvents
      ];
      stash-staging-web.restartTriggers = [
        staging
        stagingEvents
      ];
      stash-staging-worker.restartTriggers = [
        staging
        stagingEvents
      ];
    };

  patchwork.services.stash = {
    enable = true;
    # Pin to ghcr.io/patchworklabsorg/stash:<sha> once a build is known good.
    image = "ghcr.io/patchworklabsorg/stash:main";
    # 3005 and 3006 are Quilt prod and staging on batting; 3007 and 3008 are
    # Stash here. The ports are per host, so this is only for the humans.
    port = 3007;
    environmentFile = config.age.secrets.stash-env.path;
    extraEnvironmentFiles = [ config.age.secrets.stash-krater-events.path ];
    dataDir = "/data/stash";
    # Signed events to Krater production (docs/deploy.md of Stash, "Events to
    # patch apps"). Never name Krater staging here. The client id is
    # productionWeaveClientId in ../weft/krater.nix, and it is not secret. The
    # check krater-weft fails when the id or the URL is not Krater production's.
    extraEnv = {
      EVENTS_CLIENTS = "krater";
      EVENTS_KRATER_CLIENT_ID = "GwmIPZenHuqRjUjawfJyDYceEcdXDJibTbmEEkuRJDU";
      EVENTS_KRATER_URL = "https://krater.patchworklabs.org/stash/events";
    };

    # stash-staging.patchworklabs.org: RAILS_ENV=staging, its own data dir,
    # patchwork_central on hem:5432, Weave staging. Deploy a new image with
    # `sudo systemctl restart stash-staging-web`.
    staging = {
      enable = true;
      image = "ghcr.io/patchworklabsorg/stash:main";
      port = 3008;
      environmentFile = config.age.secrets.stash-staging-env.path;
      extraEnvironmentFiles = [ config.age.secrets.stash-krater-events-staging.path ];
      dataDir = "/data/stash-staging";
      workerMemory = "2g";
      # Not secret, and extraEnv overrides the env file, so nobody can point
      # staging at production Weave from the env file.
      extraEnv = {
        WEAVE_ISSUER = "https://weave-staging.patchworklabs.org";
        STASH_HOSTS = "stash-staging.patchworklabs.org";
        # One capture at a time on staging: production's two plus this on 6 GB.
        GOOD_JOB_MAX_THREADS = "1";
        # Signed events to Krater staging (docs/deploy.md of Stash, "Events to
        # patch apps"). Never name production Krater here. The client id is
        # stagingWeaveClientId in ../weft/krater.nix, and it is not secret. The
        # check krater-weft fails when the id or the URL is not Krater's.
        EVENTS_CLIENTS = "krater";
        EVENTS_KRATER_CLIENT_ID = "vTt8nTKFw7Qau8S2aBfhXrBQuCi1PbduyF0x6sH5QJo";
        EVENTS_KRATER_URL = "https://krater-staging.patchworklabs.org/stash/events";
      };
    };
  };
}
