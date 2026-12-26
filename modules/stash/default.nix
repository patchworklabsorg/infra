# modules/stash/default.nix
# Stash: the Patchwork Labs archive (Rails). Two Docker containers from one
# image: web and worker. Exported by this flake as nixosModules.stash; the
# host that runs it imports hosts/hank/stash.nix, which sets the instance
# options below. Same shape as modules/quilt.
#
# The contract with the app is docs/deploy.md in patchworklabsorg/stash.
#
# Database: Stash has no database of its own. It connects only to
# patchwork_central (skein, prod) as the role `stash`, which owns the schema
# `stash` (hosts/central-db-schema.nix). The env file holds the full
# CENTRAL_DATABASE_URL, password included:
#   postgres://stash:<password>@skein.wildebeest-stargazer.ts.net:5432/patchwork_central?sslmode=disable
# The password must be the one in secrets/central-prod-stash.age, which skein
# sets on the role. skein has no server TLS yet (modules/central-db); Tailscale
# encrypts the path, hence sslmode=disable.
#
# Files: the artifacts (MHTML, PDFs, git bundles, videos) live on the host in
# `dataDir`, bind-mounted into both containers at the same path, with
# STASH_STORAGE_SERVICE=disk and STASH_STORAGE_PATH set to it. The web
# container serves them through signed URLs; the worker writes them. An
# S3-compatible bucket is a later option: set STASH_STORAGE_SERVICE=s3 and the
# S3_* variables in the env file, and leave dataDir unused.
#
# Network: both containers use the host network (`--network host`), as Quilt
# does, so the tailnet names in the env file resolve through the host's
# /etc/hosts. The web server binds 127.0.0.1:<port>, and nginx on the host
# proxies to it.
#
# The worker runs headless Chromium, git, yt-dlp, gallery-dl and LibreOffice
# inside the container. Chromium needs a large /dev/shm (`--shm-size`), and
# the worker gets a memory limit so a runaway capture cannot take the host.
#
# Units:
#   stash-web     pulls the image, runs `./bin/rails server`. The image's
#                 entrypoint runs `db:migrate` before the server starts.
#   stash-worker  `bundle exec good_job start`. Waits for GET /up on the web
#                 server (so the migrations ran), and restarts on failure
#                 until the schema is there. It runs the image of the
#                 stash-web container and never pulls. partOf stash-web, so
#                 `systemctl restart stash-web` moves both to a new image.
#
# Image: `image` is a full ref. The default tag `main` follows the newest push
# to main. Pin it to `ghcr.io/patchworklabsorg/stash:<sha>` for a known build.
# The package is public, so no registry login is needed.
#
# Staging (optional, `staging.enable`) is a second, separate instance from the
# same `mkInstance` function: units and containers stash-staging-web and
# stash-staging-worker, its own port, image, env file, data dir and extraEnv,
# with RAILS_ENV=staging (the construction border on every page). Its
# database is patchwork_central on hem:5432 (the central staging cluster).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  dockerBin = "${config.virtualisation.docker.package}/bin/docker";
  cfg = config.patchwork.services.stash;

  # `--env 'KEY=value'` arguments for an instance's extraEnv. Each line ends
  # with the two-space indent the next docker argument expects.
  envArgs =
    env:
    lib.concatStrings (lib.mapAttrsToList (k: v: "--env ${lib.escapeShellArg "${k}=${v}"} \\\n  ") env);

  # Every unit, container and script name of one Stash instance comes from
  # `name`. Production is name = "stash".
  mkInstance =
    {
      name,
      label,
      railsEnv,
      port,
      image,
      environmentFile,
      extraEnvironmentFiles,
      dataDir,
      extraEnv,
      workerMemory,
    }:
    let
      pull = pkgs.writeShellScript "${name}-pull" ''
        set -e
        ${dockerBin} pull ${lib.escapeShellArg image}
      '';

      common = unit: {
        after = [ "docker.service" ];
        # Not `requires`: when Docker fails its first start at boot, `requires`
        # cancels this unit and nothing starts it again. With `wants` it starts,
        # fails and retries (Restart below). See patchworklabsorg/infra#140.
        wants = [ "docker.service" ];
        # An explicit stop or restart of Docker still stops or restarts this unit.
        partOf = [ "docker.service" ];
        wantedBy = [ "multi-user.target" ];
        # The worker restarts until the schema exists. Never stop retrying.
        startLimitIntervalSec = 0;
        serviceConfig = {
          Type = "simple";
          # The image carries Chromium and LibreOffice: a new layer takes a while.
          TimeoutStartSec = "15min";
          ExecStop = "${dockerBin} stop ${name}-${unit}";
          # Not on-failure: when Docker restarts, a container that exits cleanly
          # must come back too. `systemctl stop` still stops the unit.
          Restart = "always";
          RestartSec = "10s";
          StandardOutput = "journal";
          StandardError = "journal";
          SyslogIdentifier = "${name}-${unit}";
        };
      };

      # The data dir is owned by uid 1000, the `rails` user inside the image.
      # The host must reserve uid 1000 for a system account (hosts/hank gives
      # it to `stash`), or the first local login account owns the archive.
      prepareData = pkgs.writeShellScript "${name}-prepare-data" ''
        set -e
        mkdir -p ${lib.escapeShellArg dataDir}
        chown 1000:1000 ${lib.escapeShellArg dataDir}
        chmod 750 ${lib.escapeShellArg dataDir}
      '';

      # `image` is an argument: the worker runs the web container's image ID.
      run = unit: image: extraArgs: ''
        ${dockerBin} run \
          --name ${name}-${unit} \
          --network host \
          --env-file ${environmentFile}${
            lib.concatMapStrings (f: " --env-file ${f}") extraEnvironmentFiles
          } \
          --env RAILS_ENV=${railsEnv} \
          --env STASH_STORAGE_SERVICE=disk \
          --env STASH_STORAGE_PATH=${lib.escapeShellArg dataDir} \
          --volume ${lib.escapeShellArg dataDir}:${lib.escapeShellArg dataDir} \
          ${envArgs extraEnv}${extraArgs}--restart no \
          ${image}'';
    in
    {
      # ── Web (Rails) ─────────────────────────────────────────────────────────
      systemd.services."${name}-web" = lib.recursiveUpdate (common "web") {
        description = "${label} web";
        # Until the env files decrypt on this host (its key must be a recipient),
        # the unit does not start, instead of restarting and pulling every 10 s.
        unitConfig.ConditionPathExists = [ environmentFile ] ++ extraEnvironmentFiles;
        serviceConfig = {
          ExecStartPre = [
            prepareData
            pull
            "-${dockerBin} stop ${name}-web"
            "-${dockerBin} rm ${name}-web"
          ];
          # Same command as the image's CMD, on the loopback port. The
          # entrypoint matches `./bin/rails server` and migrates first.
          ExecStart = pkgs.writeShellScript "${name}-web-start" ''
            exec ${run "web" (lib.escapeShellArg image) ""} \
              ./bin/rails server -b 127.0.0.1 -p ${toString port}
          '';
        };
      };

      # ── Worker (GoodJob) ────────────────────────────────────────────────────
      # Runs the captures. It never migrates, so it waits for the web server,
      # which migrates before it answers /up.
      systemd.services."${name}-worker" = lib.recursiveUpdate (common "worker") {
        description = "${label} worker";
        after = [
          "docker.service"
          "${name}-web.service"
        ];
        partOf = [
          "docker.service"
          "${name}-web.service"
        ];
        serviceConfig = {
          ExecStartPre = [
            "-${dockerBin} stop ${name}-worker"
            "-${dockerBin} rm ${name}-worker"
            (pkgs.writeShellScript "${name}-wait-for-web" ''
              echo "Waiting for the web server (migrations)..."
              until ${pkgs.curl}/bin/curl -fsS -o /dev/null \
                  http://127.0.0.1:${toString port}/up; do
                sleep 5
              done
            '')
          ];
          # The image ID of the running web container, so web and worker run
          # the same build even when `main` moved since the web unit started.
          ExecStart = pkgs.writeShellScript "${name}-worker-start" ''
            set -e
            image="$(${dockerBin} inspect -f '{{.Image}}' ${name}-web)"
            exec ${run "worker" "\"$image\"" "--shm-size 1g --memory ${workerMemory} --memory-swap ${workerMemory} \\\n  "} \
              bundle exec good_job start
          '';
        };
      };
    };

  instanceOptions = defaults: {
    port = lib.mkOption {
      type = lib.types.port;
      default = defaults.port;
      description = "Loopback port the web server binds to. The host's reverse proxy proxies to it.";
    };

    image = lib.mkOption {
      type = lib.types.str;
      default = "ghcr.io/patchworklabsorg/stash:main";
      example = "ghcr.io/patchworklabsorg/stash:0123abc";
      description = ''
        Image ref for web and worker. Pin it to a commit sha for a known build.
        Each start of the web unit pulls it again.
      '';
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Path to the env file (an agenix secret) with the variables in
        docs/deploy.md of patchworklabsorg/stash: CENTRAL_DATABASE_URL,
        SECRET_KEY_BASE, STASH_HOSTS, WEAVE_ISSUER, WEAVE_CLIENT_ID,
        WEAVE_CLIENT_SECRET, and optionally GITHUB_TOKEN.
      '';
    };

    extraEnvironmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = ''
        More env files (agenix secrets) for web and worker, for example a
        secret that Stash shares with another app. A later file overrides an
        earlier one, and all of them override environmentFile.
      '';
    };

    dataDir = lib.mkOption {
      type = lib.types.path;
      default = defaults.dataDir;
      description = ''
        Directory on the host that holds the archived files (Active Storage
        disk service). Bind-mounted into both containers at the same path.
        Back it up: it is the archive.
      '';
    };

    workerMemory = lib.mkOption {
      type = lib.types.str;
      default = "3g";
      description = ''
        Docker memory limit of the worker container (Chromium, LibreOffice,
        yt-dlp). Swap is capped at the same value, so the limit is the whole
        footprint and zram on the host does not stretch it.
      '';
    };

    extraEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        RAILS_LOG_LEVEL = "debug";
      };
      description = ''
        Extra container env for web and worker. It overrides the env file, so
        do not put a value here that you want to change in the env file.
      '';
    };
  };
in
{
  options.patchwork.services.stash = {
    enable = lib.mkEnableOption "Stash, the Patchwork Labs archive";
  }
  // instanceOptions {
    port = 3007;
    dataDir = "/data/stash";
  }
  // {
    staging = {
      enable = lib.mkEnableOption ''
        a Stash staging instance (stash-staging-web and stash-staging-worker,
        RAILS_ENV=staging, own port, image, env file and data dir) alongside
        production
      '';
    }
    // instanceOptions {
      port = 3008;
      dataDir = "/data/stash-staging";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      (mkInstance {
        name = "stash";
        label = "Stash";
        railsEnv = "production";
        inherit (cfg)
          port
          image
          environmentFile
          extraEnvironmentFiles
          dataDir
          extraEnv
          workerMemory
          ;
      })

      (lib.mkIf cfg.staging.enable (mkInstance {
        name = "stash-staging";
        label = "Stash staging";
        railsEnv = "staging";
        inherit (cfg.staging)
          port
          image
          environmentFile
          extraEnvironmentFiles
          dataDir
          extraEnv
          workerMemory
          ;
      }))
    ]
  );
}
