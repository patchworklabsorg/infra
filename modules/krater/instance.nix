# One Krater instance. ./default.nix imports this twice: staging
# (patchwork.services.krater, names krater-*) and production
# (patchwork.services.krater-production, names krater-prod-*). Each instance has
# its own units, Docker network, image repository, state and run directories,
# loopback ports and CI deploy user, so the two can run on one host.
{
  # The option path under patchwork.services, and the prefix of every name.
  optName,
  prefix,
  defaultPort,
  defaultStoragePort,
  defaultGatewayPort,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.patchwork.services.${optName};
  dockerBin = "${config.virtualisation.docker.package}/bin/docker";

  stateDir = "/var/lib/${prefix}";
  secretsDir = "${stateDir}/secrets";
  revFile = "${stateDir}/source-rev";
  deployUser = "${prefix}-deploy";
  followFailedFile = "${stateDir}/follow-failed-rev";
  followMaxAttempts = 3;
  followHoldFile = "${stateDir}/follow-hold";
  skipBackupFile = "${stateDir}/skip-backup";
  # owner/name of `repo` on GitHub, for the check-runs API. null for another host.
  githubSlug =
    let
      m = builtins.match "https://github\\.com/([^/]+/[^/.]+)(\\.git)?/?" cfg.repo;
    in
    if m == null then null else builtins.head m;
  envDir = "/run/${prefix}";

  # Exits 3 when the database is at a migration this image does not have: a newer release ran
  # it, and this is an older one starting again (a failed deploy, a revert). Migrations only add
  # (Krater's docs/dev/production.md), so the older code can run on that schema, but
  # `alembic upgrade head` would fail on the unknown revision.
  dbIsNewer = lib.escapeShellArg ''
    import sys
    from alembic.config import Config
    from alembic.runtime.migration import MigrationContext
    from alembic.script import ScriptDirectory
    from krater.db import get_engine
    known = {r.revision for r in ScriptDirectory.from_config(Config("alembic.ini")).walk_revisions()}
    with get_engine().connect() as c:
        current = set(MigrationContext.configure(c).get_current_heads())
    sys.exit(3 if current - known else 0)
  '';

  # Sets $workerStopped to 1 when an admin stopped the worker, and to nothing otherwise. A deploy leaves such a
  # worker stopped, so it must not wait for it. `failed` counts too: a worker that crashes is never left in it
  # (Restart=always, no start limit), only a stop that ends with an error is, and a deploy does not start it
  # (try-restart). A worker that is `deactivating` is between two runs.
  readWorkerStopped = ''
    case "$(${systemctl} show --property ActiveState --value ${prefix}-worker)" in
      inactive | failed) workerStopped=1 ;;
      *) workerStopped="" ;;
    esac
  '';

  # The only command a CI deploy key may run (`restrict,command=` on each key). CI sends one full
  # commit SHA as the ssh command, or `ping` to check that it can log in. No shell, no forwarding.
  systemctl = "${config.systemd.package}/bin/systemctl";
  deployCommand = pkgs.writeShellScript "${prefix}-deploy" ''
    set -euo pipefail
    sha=''${SSH_ORIGINAL_COMMAND:-}
    if [ "$sha" = ping ]; then
      echo ok
      exit 0
    fi
    if ! [[ $sha =~ ^[0-9a-f]{40}$ ]]; then
      echo "${prefix}-deploy: send one full 40-character commit SHA" >&2
      exit 2
    fi
    # One deploy at a time: ${prefix}-follow takes the same lock. The lock is on source-rev, the one file in
    # the state directory that this user can open for writing, and it lasts until this script ends.
    exec 8<> ${revFile}
    if ! ${pkgs.util-linux}/bin/flock --wait 600 8; then
      echo "${prefix}-deploy: another deploy is still running" >&2
      exit 1
    fi
    # A failed build or start puts the old SHA back. Otherwise the next restart of ${prefix}-web (a
    # reboot, a host deploy) would try the broken commit again.
    old=$(cat ${revFile} 2>/dev/null || true)
    # An empty source-rev means the `rev` fallback.
    restore() {
      if [ -n "$old" ]; then
        echo "$old" > ${revFile}
      else
        : > ${revFile}
      fi
    }
    notStarted() {
      restore
      echo "${prefix}-deploy: $sha did not start; starting '$old' again" >&2
      /run/wrappers/bin/sudo /run/current-system/sw/bin/systemctl restart ${prefix}-web || true
      exit 1
    }
    echo "$sha" > ${revFile}
    if ! /run/wrappers/bin/sudo /run/current-system/sw/bin/systemctl start ${prefix}-build; then
      restore
      echo "${prefix}-deploy: the build of $sha failed; source-rev is back at '$old'" >&2
      exit 1
    fi
    ${readWorkerStopped}
    units=${prefix}-web
    if [ -n "$workerStopped" ]; then
      echo "${prefix}-deploy: ${prefix}-worker is stopped and stays stopped"
    else
      units="$units ${prefix}-worker"
    fi
    invocation() { ${systemctl} show --property InvocationID --value "$1"; }
    oldWorker=$(invocation ${prefix}-worker)
    # Prints the runs of the units, when each one is active. `systemctl is-active a b` succeeds when only one
    # is. The worker restarts with ${prefix}-web, and the old one can still be finishing its tasks: it must be
    # another run.
    activeRuns() {
      for unit in $units; do
        ${systemctl} is-active --quiet "$unit" || return 1
        run=$(invocation "$unit")
        if [ "$unit" = ${prefix}-worker ] && [ "$run" = "$oldWorker" ]; then return 1; fi
        echo "$run"
      done
    }
    /run/wrappers/bin/sudo /run/current-system/sw/bin/systemctl restart ${prefix}-web || notStarted
    # The same runs for 10 seconds: a unit that crashes is active for a moment on each try. A worker that
    # crashes later than that passes.
    last=""
    same=0
    for _ in $(seq 1 ${if cfg.blueGreen.enable then "120" else "30"}); do
      if ! runs=$(activeRuns); then
        same=0
      elif [ "$runs" = "$last" ]; then
        same=$((same + 1))
      else
        last=$runs
        same=0
      fi
      if [ "$same" -ge 5 ]; then
        echo "${prefix}-deploy: $sha runs ($units)"
        exit 0
      fi
      sleep 2
    done
    ${systemctl} is-active $units || true
    notStarted
  '';

  baseUrl = "https://${cfg.domain}";

  partnerOn = cfg.compute.enable && cfg.compute.partnerSitesFile != null;
  # Where the containers see compute.partnerSitesFile.
  partnerSitesMount = "/run/secrets/partner-sites.json";
  partnerBusyOn = partnerOn && cfg.compute.partnerBusyDir != null;
  partnerBusyMount = "/run/partner-busy";
  azureOn = cfg.compute.enable && cfg.compute.azure.enable;
  # Where the worker sees compute.azure.credentialsFile. Only the worker gets it.
  azureCredentialsMount = "/run/secrets/azure-credentials.json";
  # What Krater Compute rents from, in Krater's order.
  computeProviders = [
    "vast"
  ]
  ++ lib.optional cfg.compute.lambda.enable "lambda"
  ++ lib.optional azureOn "azure"
  ++ lib.optional partnerOn "partner";

  # Non-secret settings for the portal, worker and migrations. Krater refuses to start in production
  # with any stub/fake mode, so these are all fixed.
  appEnv = {
    KRATER_ENV = "production";
    KRATER_BASE_URL = baseUrl;
    # Proxies that append to X-Forwarded-For: Traefik. Raise it through extraEnv when another proxy
    # (Cloudflare) is in front too; rate limits key on the client address this picks out.
    KRATER_TRUSTED_PROXY_COUNT = "1";
    KRATER_WEAVE_MODE = "live";
    KRATER_WEAVE_ISSUER = cfg.weave.issuer;
    KRATER_WEAVE_CLIENT_ID = cfg.weave.clientId;
    # With more than Vast, the provider list replaces the single-provider switch (Krater refuses both disagreeing).
    KRATER_COMPUTE_MODE =
      if cfg.compute.enable && computeProviders == [ "vast" ] then "vast" else "off";
    # Live even with compute off: the budget estimator's GPU prices come from a public catalog on GitHub.
    KRATER_PRICING_MODE = "live";
    KRATER_SLACK_MODE = "live";
    KRATER_SLACK_FEED_CHANNEL_ID = cfg.slackFeedChannelId;
    KRATER_S3_MODE = "live";
    KRATER_S3_ENDPOINT_URL = "http://${prefix}-storage:8333";
    KRATER_S3_PUBLIC_ENDPOINT_URL = "https://${cfg.storage.domain}";
  }
  # The store's size, for Krater's "storage 80% full" alert and its admin overview. Each volume is 1 GB. With 0
  # volumes (sized from free disk) Krater can't know it, so the variable is left out and the alert is off.
  // lib.optionalAttrs (cfg.storage.maxVolumes > 0) {
    KRATER_COMPUTE_STORE_CAPACITY_GB = toString cfg.storage.maxVolumes;
  }
  // lib.optionalAttrs cfg.compute.enable {
    KRATER_VAST_MODE = "live";
    # The scheduler destroys unknown instances with this prefix: unique per deployment on one Vast account.
    # Never null here: an assertion requires it when compute is on.
    KRATER_COMPUTE_LABEL_PREFIX = toString cfg.compute.labelPrefix;
    # Rented machines download the runner from here, and it reports here.
    KRATER_COMPUTE_RUNNER_URL = baseUrl;
  }
  // lib.optionalAttrs (cfg.compute.enable && computeProviders != [ "vast" ]) {
    KRATER_COMPUTE_PROVIDERS = lib.concatStringsSep "," computeProviders;
  }
  // lib.optionalAttrs partnerOn { KRATER_PARTNER_SITES_FILE = partnerSitesMount; }
  // lib.optionalAttrs partnerBusyOn { KRATER_PARTNER_BUSY_DIR = partnerBusyMount; }
  // lib.optionalAttrs cfg.compute.definitionFiles { KRATER_COMPUTE_DEFINITION_FILES = "true"; }
  // lib.optionalAttrs (cfg.compute.enable && cfg.compute.lambda.enable) {
    KRATER_LAMBDA_MODE = "live";
    KRATER_LAMBDA_SSH_KEY_NAME = cfg.compute.lambda.sshKeyName;
  }
  # The path is the worker's: the portal's containers have no such file, and never read it.
  // lib.optionalAttrs azureOn {
    KRATER_AZURE_MODE = "live";
    KRATER_AZURE_CREDENTIALS_FILE = azureCredentialsMount;
    KRATER_AZURE_RESOURCE_GROUP = cfg.compute.azure.resourceGroup;
    KRATER_AZURE_REGIONS = lib.concatStringsSep "," cfg.compute.azure.regions;
  }
  // lib.optionalAttrs (azureOn && cfg.compute.azure.builds) {
    # Krater builds teams' definition files on Azure itself, in the jobs' subscription, resource group and login.
    KRATER_COMPUTE_DEFINITION_BUILDER = "azure";
    KRATER_AZURE_BUILDS_SHARE_JOBS_SUBSCRIPTION = "true";
  }
  // lib.optionalAttrs (cfg.weave.cliClientId != "") {
    KRATER_WEAVE_CLI_CLIENT_ID = cfg.weave.cliClientId;
  }
  // cfg.extraEnv;

  # --add-host for each extraHosts entry: the containers are on the `krater` bridge network, so
  # Docker's DNS answers them from the host's resolvers, not from /etc/hosts.
  hostArgs = lib.concatStringsSep " " (
    lib.mapAttrsToList (name: ip: "--add-host ${lib.escapeShellArg "${name}:${ip}"}") cfg.extraHosts
  );

  envArgs =
    env:
    lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "--env ${lib.escapeShellArg "${k}=${v}"}") env);

  # Every container that reads Krater's settings gets these. `--mount`, not `--volume`: a missing file is an
  # error, not a new empty directory. A running container keeps the old file when the secret changes, so
  # `converge` counts its content among the settings (`envsum`).
  appArgs =
    envArgs appEnv
    + lib.optionalString partnerOn " --mount type=bind,source=${cfg.compute.partnerSitesFile},target=${partnerSitesMount},readonly"
    # The folder, not its files: the writer replaces them, and a mounted file stays the old one.
    + lib.optionalString partnerBusyOn " --mount type=bind,source=${cfg.compute.partnerBusyDir},target=${partnerBusyMount},readonly";

  # Run before a release starts. With partner compute it also reads the sites file strictly: a running Krater only
  # logs an error in it, and treats every job of that site as gone. The journal gets no text from the file, which
  # Krater's messages may quote.
  settingsCheck = lib.escapeShellArg (
    "from krater.config import get_settings; get_settings()"
    + lib.optionalString partnerOn (
      "\n"
      + ''
        import sys
        from krater.partner.sites import load
        try:
            load(get_settings().partner_sites_file)
        except Exception as exc:
            safe = ("can't read the partner sites file", "the partner sites file isn't JSON")
            why = str(exc) if str(exc).startswith(safe) else "an entry in the partner sites file is wrong"
            sys.exit(f"{why}. To see all of it, check the file by hand: python -m krater.partner.sites new FILE")''
    )
    + lib.optionalString partnerBusyOn (
      "\n"
      + ''
        # A new process that can't read a site's busy times lets its running jobs carry on through them.
        source = "krater.partner.busy_file:busy"
        codes = [s.code for s in load(get_settings().partner_sites_file).sites if s.busy_source == source and not s.ended]
        if codes:
            from datetime import UTC, datetime, timedelta
            try:
                from krater.partner.busy_file import busy
                for code in codes:
                    busy(code, datetime.now(UTC), datetime.now(UTC) + timedelta(days=8))
            except Exception as exc:
                sys.exit(f"can't read a partner site's file of busy times ({type(exc).__name__}). Once it's good again, remove ${followFailedFile} if it exists, or the follow timer may not try this release again")''
    )
  );

  # Writes /run/<prefix>/<name>.env with only the listed keys of the env file, renamed `from` -> `to`.
  writeEnvScript =
    name: pairs:
    pkgs.writeShellScript "${prefix}-${name}-env" ''
      set -euo pipefail
      install -d -m 0700 ${envDir}
      umask 077
      sed -n ${
        lib.concatMapStringsSep " " (p: "-e ${lib.escapeShellArg "s/^${p.from}=/${p.to}=/p"}") pairs
      } ${cfg.environmentFile} > ${envDir}/${name}.env
    '';
  same =
    keys:
    map (k: {
      from = k;
      to = k;
    }) keys;

  # The portal and worker get every KRATER_ key of the env file, the database URL among them, and of
  # extraEnvironmentFiles.
  writeAppEnv = pkgs.writeShellScript "${prefix}-app-env" ''
    set -euo pipefail
    install -d -m 0700 ${envDir}
    umask 077
    if ! grep -q '^KRATER_DATABASE_URL=.' ${cfg.environmentFile}; then
      echo "krater: KRATER_DATABASE_URL is missing from ${cfg.environmentFile}" >&2
      exit 1
    fi
    {
      grep -E '^KRATER_' ${cfg.environmentFile}
      ${lib.concatMapStrings (f: "grep -E '^KRATER_' ${f}\n") cfg.extraEnvironmentFiles}
    } > ${envDir}/app.env
  '';

  # The portal's env: app.env, the project-secrets keys (comma-separated, newest first) and the KRATER_ keys of
  # webEnvironmentFiles.
  writeWebEnv = pkgs.writeShellScript "${prefix}-web-env" ''
    set -euo pipefail
    umask 077
    {
      cat ${envDir}/app.env
      ${lib.optionalString (cfg.projectSecretsKeyFile != null) ''
        keys=$(grep -vE '^[[:space:]]*(#|$)' ${cfg.projectSecretsKeyFile} | tr -d '[:blank:]' | paste -sd, -)
        echo "KRATER_PROJECT_SECRETS_KEY=$keys"
      ''}${lib.concatMapStrings (f: "grep -E '^KRATER_' ${f}\n") cfg.webEnvironmentFiles}
    } > ${envDir}/web.env
  '';

  # The worker's env: app.env plus the Vast key (and Lambda's, when on). Nothing else ever gets the keys.
  writeWorkerEnv = pkgs.writeShellScript "${prefix}-worker-env" ''
    set -euo pipefail
    umask 077
    {
      cat ${envDir}/app.env
      ${lib.optionalString cfg.compute.enable ''
        echo "KRATER_VAST_API_KEY=$(tr -d '[:space:]' < ${cfg.compute.vastKeyFile})"
      ''}
      ${lib.optionalString (cfg.compute.enable && cfg.compute.lambda.enable) ''
        echo "KRATER_LAMBDA_API_KEY=$(tr -d '[:space:]' < ${cfg.compute.lambda.keyFile})"
      ''}
    } > ${envDir}/worker.env
  '';

  # Sets $rev and $image from source-rev (or the `rev` fallback). Only a full SHA is accepted: a
  # branch name would make krater:<tag> stale the moment the branch moved.
  resolveImage = ''
    rev=${lib.escapeShellArg cfg.rev}
    if [ -s ${revFile} ]; then
      rev=$(tr -d '[:space:]' < ${revFile})
    fi
    if ! [[ $rev =~ ^[0-9a-f]{40}$ ]]; then
      echo "${prefix}: '$rev' is not a full 40-character commit SHA (${revFile})" >&2
      exit 1
    fi
    image="${prefix}:$rev"
  '';

  # The unit already writes what an attached container prints to the journal. With Docker's own journald
  # driver each line was stored twice.
  unitLogs = "--log-driver none";

  # A `docker run` container as a systemd service, in the style of the Weave module: the unit owns the
  # container's lifecycle (`--restart no`, systemd restarts it).
  #
  # No unit here has `requires`: when Docker fails its first start at boot, `requires` cancels the unit and
  # nothing starts it again. With `wants` each unit starts, fails and retries (Restart) until what it needs is
  # there. `partOf` keeps the other half of `requires`: an explicit stop or restart of a needed unit still
  # reaches this one. See patchworklabsorg/infra#140. `needs` are the units that get both.
  mkContainer =
    {
      name,
      description,
      after ? [ ],
      wants ? [ ],
      needs ? [ ],
      preStart ? [ ],
      start,
      timeoutStart ? null,
      stopTimeout ? null,
    }:
    {
      inherit description;
      after = [
        "docker.service"
        "${prefix}-network.service"
      ]
      ++ after;
      wants = [
        "docker.service"
        "${prefix}-network.service"
      ]
      ++ needs
      ++ wants;
      partOf = [
        "docker.service"
        "${prefix}-network.service"
      ]
      ++ needs;
      wantedBy = [ "multi-user.target" ];
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "simple";
        ExecStartPre = [
          "-${dockerBin} stop ${prefix}-${name}"
          "-${dockerBin} rm ${prefix}-${name}"
        ]
        ++ preStart;
        ExecStart = pkgs.writeShellScript "${prefix}-${name}-start" start;
        ExecStop =
          if stopTimeout == null then
            "${dockerBin} stop ${prefix}-${name}"
          else
            "${dockerBin} stop --time ${toString stopTimeout} ${prefix}-${name}";
        Restart = "always";
        RestartSec = "10s";
        StandardOutput = "journal";
        StandardError = "journal";
        SyslogIdentifier = "${prefix}-${name}";
      }
      // lib.optionalAttrs (timeoutStart != null) { TimeoutStartSec = timeoutStart; }
      // lib.optionalAttrs (stopTimeout != null) { TimeoutStopSec = stopTimeout + 30; };
    };

  # Pull the image, but start with the local copy when the pull fails and one is
  # there. The portal and the worker cannot use storage while it is down, so a
  # registry or DNS blip at a switch must not stop it.
  pull =
    image:
    pkgs.writeShellScript "${prefix}-pull" ''
      # A bound well under the unit's 90s start timeout, so a pull that hangs on DNS still falls back.
      if ! ${pkgs.coreutils}/bin/timeout 45 ${dockerBin} pull ${lib.escapeShellArg image}; then
        if ${dockerBin} image inspect ${lib.escapeShellArg image} >/dev/null 2>&1; then
          echo "${prefix}: pull of ${image} failed; starting the local copy" >&2
        else
          exit 1
        fi
      fi
    '';

  # ── Blue/green portal (blueGreen.enable) ───────────────────────────────────
  # ${prefix}-web is then a oneshot that makes the release in source-rev the one serving, with no
  # gap: it migrates while the running container keeps serving (Krater's migrations only add, so the
  # running release works on the newer schema), starts the new release in the idle slot (blue on
  # `port`, green on `blueGreen.standbyPort`), waits for its /healthz to answer 200, points nginx at it
  # (`blueGreen.upstreamFile`, then a reload, which lets requests in flight finish), and only then
  # stops the old container, giving uvicorn 30 s to finish its requests. A release that never gets
  # healthy is removed and the old one keeps serving. The worker keeps running on the old release until the
  # new one is healthy, then restarts on it (`move_worker`). Run again with the same release and settings (a
  # reboot, a second restart), it changes nothing. The containers are Docker's (--restart
  # unless-stopped), not systemd units, so a restart of this unit never stops the one serving.
  activeFile = "${stateDir}/active-slot";
  # The follow timer's health check: the serving slot's port, read at run time under blue/green.
  healthPort = if cfg.blueGreen.enable then "$port" else toString cfg.port;
  slotPort = slot: if slot == "blue" then cfg.port else cfg.blueGreen.standbyPort;
  # The shell gateway is in the same image, so it starts again on each new release. Open shells end; their jobs go
  # on. Only where a new release serves, not where the one serving stays: a restart that changes nothing keeps them.
  # Nothing at all without the gateway, so that instance's converge stays as it was.
  restartGateway = lib.optionalString cfg.shellGateway.enable ''

    systemctl --no-block try-restart ${prefix}-gateway.service'';
  converge = pkgs.writeShellApplication {
    name = "${prefix}-web-converge";
    runtimeInputs = [
      config.virtualisation.docker.package
      config.systemd.package
      pkgs.coreutils
      pkgs.curl
      pkgs.util-linux
    ];
    text = ''
      exec 9> /run/${prefix}-web-converge.lock
      flock 9
      ${resolveImage}
      if ! docker image inspect "$image" >/dev/null 2>&1; then
        echo "${prefix}: $image isn't built; run: systemctl start ${prefix}-build" >&2
        exit 1
      fi
      ${writeAppEnv}
      ${writeWebEnv}
      # The serving container's settings: its env file and the module's env. A container started with
      # other settings is replaced even when its image is the same, so a changed secret or option
      # reaches the site (the restart triggers alone would find the image serving and change nothing).
      envsum=$( { cat ${envDir}/web.env; printf '%s\n' ${lib.escapeShellArg appArgs}; ${lib.optionalString partnerOn "cat ${cfg.compute.partnerSitesFile}; "}} | sha256sum | cut -d' ' -f1)

      port_of() {
        if [ "$1" = blue ]; then echo ${toString (slotPort "blue")}; else echo ${toString (slotPort "green")}; fi
      }
      running() {
        [ "$(docker inspect --format '{{.State.Running}}' "${prefix}-web-$1" 2>/dev/null)" = true ]
      }
      healthy() {
        curl -fsS -o /dev/null --max-time 5 "http://127.0.0.1:$(port_of "$1")/healthz"
      }
      # Points nginx at a slot. The file survives a reboot; nginx reads it at start and on reload.
      serve() {
        want="server 127.0.0.1:$(port_of "$1");"
        if [ "$(cat ${cfg.blueGreen.upstreamFile} 2>/dev/null)" != "$want" ]; then
          echo "$want" > ${cfg.blueGreen.upstreamFile}.new
          chmod 0644 ${cfg.blueGreen.upstreamFile}.new
          mv ${cfg.blueGreen.upstreamFile}.new ${cfg.blueGreen.upstreamFile}
          systemctl try-reload-or-restart nginx.service
        fi
        echo "$1" > ${activeFile}
      }

      # Restarts the worker on the release and settings just prepared. Without waiting: the unit is ordered
      # after this one, so its start waits for this script to end. A worker an admin stopped stays stopped.
      move_worker() {
        echo "$image" > ${envDir}/image
        systemctl --no-block try-restart ${prefix}-worker.service
      }

      # The one container from before blue/green (stopped by its old unit) holds no port, but its name
      # would confuse `docker ps`.
      docker rm -f ${prefix}-web >/dev/null 2>&1 || true

      active=$(cat ${activeFile} 2>/dev/null || true)
      if [ "$active" != blue ] && [ "$active" != green ]; then
        active=""
      fi
      if [ -n "$active" ] && running "$active" \
        && [ "$(docker inspect --format '{{.Config.Image}}' "${prefix}-web-$active")" = "$image" ] \
        && [ "$(docker inspect --format '{{index .Config.Labels "krater.env"}}' "${prefix}-web-$active")" = "$envsum" ] \
        && healthy "$active"; then
        serve "$active"
        move_worker
        echo "${prefix}: $image already serves from the $active slot"
        exit 0
      fi
      if [ "$active" = blue ]; then new=green; else new=blue; fi

      # Settings first, so a wrong value fails at once with Krater's message.
      if ! docker run --rm \
        --network ${prefix} \
        ${hostArgs} \
        --env-file ${envDir}/app.env \
        ${appArgs} \
        "$image" \
        python -c ${settingsCheck}; then
        echo "${prefix}: the settings are not valid (see the error above). Fix ${cfg.environmentFile} or the module options." >&2
        exit 1
      fi
      echo "Waiting for the database..."
      until docker run --rm \
        --network ${prefix} \
        ${hostArgs} \
        --env-file ${envDir}/app.env \
        ${appArgs} \
        "$image" \
        python -c 'from krater.db import get_engine; get_engine().connect().close()'; do
        sleep 5
      done
      # Migrations (they only add, so the release serving now keeps working), then the bucket and its
      # CORS rule. An older release on a database a newer one migrated starts without migrating.
      # shellcheck disable=SC2016
      docker run --rm \
        --network ${prefix} \
        ${hostArgs} \
        --env-file ${envDir}/app.env \
        ${appArgs} \
        "$image" \
        sh -c 'python -c "$1"; s=$?
          if [ "$s" = 3 ]; then echo "The database is at a newer migration than this release; starting without migrating."
          elif [ "$s" = 0 ]; then alembic upgrade head || exit 1
          else exit "$s"; fi
          python -m krater.storage.ensure_bucket' sh ${dbIsNewer}

      echo "${prefix}: starting $image in the $new slot (port $(port_of "$new"))"
      docker rm -f "${prefix}-web-$new" >/dev/null 2>&1 || true
      docker run --detach \
        --name "${prefix}-web-$new" \
        --network ${prefix} \
        ${hostArgs} \
        --publish "127.0.0.1:$(port_of "$new"):8000" \
        --env-file ${envDir}/web.env \
        ${appArgs} \
        --label "krater.env=$envsum" \
        --restart unless-stopped \
        --log-driver journald \
        --log-opt tag=${prefix}-web \
        "$image" >/dev/null
      # An HTTP 200, not an open port: Docker's proxy takes connections before uvicorn listens.
      ok=""
      for _ in $(seq 1 90); do
        if healthy "$new"; then
          ok=1
          break
        fi
        if ! running "$new"; then
          break
        fi
        sleep 2
      done
      if [ -z "$ok" ]; then
        docker logs --tail 60 "${prefix}-web-$new" >&2 || true
        docker rm -f "${prefix}-web-$new" >/dev/null 2>&1 || true
        echo "${prefix}: $image did not answer /healthz; ''${active:-nothing} keeps serving" >&2
        exit 1
      fi

      # The worker first: once the new portal serves, it can queue a task the old worker doesn't know.
      move_worker
      serve "$new"
      echo "${prefix}: $image serves from the $new slot"${restartGateway}
      # The reload keeps nginx's old workers until the requests they hold are done; give those a moment,
      # then let uvicorn finish what it has (SIGTERM, 30 s) before the old release goes.
      if [ "$new" = blue ]; then old=green; else old=blue; fi
      if docker inspect "${prefix}-web-$old" >/dev/null 2>&1; then
        sleep 5
        docker stop --time 30 "${prefix}-web-$old" >/dev/null || true
        docker rm -f "${prefix}-web-$old" >/dev/null 2>&1 || true
        echo "${prefix}: stopped the $old slot"
      fi
    '';
  };

  blueGreenWeb = {
    description = "Krater web: serve the release in source-rev (blue/green)";
    after = [
      "docker.service"
      "${prefix}-network.service"
      "${prefix}-build.service"
      "${prefix}-storage.service"
      "network-online.target"
    ];
    # `wants` and `partOf`, not `requires`: see mkContainer.
    wants = [
      "network-online.target"
      "docker.service"
      "${prefix}-network.service"
      "${prefix}-build.service"
      "${prefix}-storage.service"
    ];
    partOf = [
      "docker.service"
      "${prefix}-network.service"
      "${prefix}-build.service"
      "${prefix}-storage.service"
    ];
    wantedBy = [ "multi-user.target" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # After a reboot the worker waits for this unit to write its env and image. The wait grows to 5 minutes,
      # because each try of a release that can't start pulls or builds its image and runs the migrations.
      Restart = "on-failure";
      RestartSec = "10s";
      RestartSteps = 5;
      RestartMaxDelaySec = "5min";
      # Waiting for the database, migrations and the new release's start.
      TimeoutStartSec = "15min";
      ExecStart = lib.getExe converge;
      StandardOutput = "journal";
      StandardError = "journal";
      SyslogIdentifier = "${prefix}-web";
    };
  };
in
{
  options.patchwork.services.${optName} = {
    enable = lib.mkEnableOption "Krater, the Project Ganymede portal";

    repo = lib.mkOption {
      type = lib.types.str;
      default = "https://github.com/patchworklabsorg/krater.git";
      description = "Git repository krater-build fetches the source from. Must be readable without credentials.";
    };

    registry = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "ghcr.io/patchworklabsorg/krater";
      description = ''
        Where Krater's CI pushes the image of each commit on main, as <registry>:<full sha>. ${prefix}-build
        pulls it from here, and builds from `repo` only when the pull fails (an older commit, the registry
        down). `follow.requireChecks` waits for this image, so a commit without one needs a deploy by hand. The image must carry the label org.patchworklabs.krater.rev=<sha>. Pulled without
        credentials, so the package must be public. null always builds from source.
      '';
    };

    rev = lib.mkOption {
      type = lib.types.strMatching "[0-9a-f]{40}";
      description = ''
        Fallback commit (full SHA) to build when /var/lib/${prefix}/source-rev is empty. Deploys write
        source-rev instead of changing this. Must be pushed to `repo`.
      '';
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = "Env file (an agenix secret) with the keys listed at the top of this module.";
    };

    extraEnvironmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = ''
        More env files (agenix secrets) whose KRATER_ lines the portal, the worker and the migrations all get, such
        as the login of a hosted store for compute files. A file that is missing or has no KRATER_ line fails the
        start.
      '';
    };

    webEnvironmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = ''
        More env files (agenix secrets), for example a secret that Krater shares with another app. Their KRATER_
        lines go into the portal's env only. The other lines are for the other app and stay out. A file that is
        missing or has no KRATER_ line fails the start.
      '';
    };

    projectSecretsKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Fernet keys for project secrets (an agenix secret): one per line, newest first, so a key can be
        rotated by adding a new first line. Read into the portal's env only. Null turns project secrets off.
        Losing it loses every stored project secret.
      '';
    };

    domain = lib.mkOption {
      type = lib.types.str;
      example = "krater.patchworklabs.org";
      description = "Public hostname of the portal. Slack, the `krater` CLI and rented machines' runners call it too.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = defaultPort;
      description = "Loopback host port for the portal container (Traefik proxies to it).";
    };

    slackFeedChannelId = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Slack channel id for the public project feed. Empty turns the feed off.";
    };

    weave = {
      issuer = lib.mkOption {
        type = lib.types.str;
        example = "https://weave.patchworklabs.org";
        description = "Weave's OIDC issuer URL, exactly as its discovery document states it.";
      };
      clientId = lib.mkOption {
        type = lib.types.str;
        description = "Client id of Krater's Weave app (redirect URI https://<domain>/auth/callback).";
      };
      cliClientId = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = ''
          Client id of the `krater` CLI's public Weave app (redirect URI urn:ietf:wg:oauth:2.0:oob; Krater's
          docs/compute/cli.md). Empty turns the CLI's API off.
        '';
      };
    };

    storage = {
      domain = lib.mkOption {
        type = lib.types.str;
        example = "krater-storage.patchworklabs.org";
        description = "Public hostname of the bucket. Browsers upload screenshots to it, and rented machines their checkpoints.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = defaultStoragePort;
        description = "Loopback host port for the S3 gateway.";
      };
      image = lib.mkOption {
        type = lib.types.str;
        default = "chrislusf/seaweedfs:4.47";
        description = "SeaweedFS image. 4.47 is the version Krater's staging ran; bump it only after a staging run.";
      };
      maxVolumes = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        description = ''
          The most 1 GB SeaweedFS volumes the store may make (-volume.max). This caps the bucket's disk use.
          0 sizes the limit from free disk, which lets the store fill the host's disk.
        '';
      };
    };

    compute = {
      enable = lib.mkEnableOption ''
        Krater Compute: the worker rents Vast.ai machines for members' jobs and boxes
        (KRATER_COMPUTE_MODE=vast). Turn it on only after Krater's paid checks in docs/compute/README.md
      '';
      vastKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "File holding the Vast.ai API key (an agenix secret, the bare key). Read into the worker's env only.";
      };
      labelPrefix = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[a-z0-9-]+-");
        default = null;
        example = "krater-staging-";
        description = ''
          Required when compute.enable is true.
          Label prefix of the instances this deployment rents. The scheduler destroys instances with this
          prefix that it doesn't know, so no other deployment or script on the same Vast account may use it.
        '';
      };
      lambda = {
        enable = lib.mkEnableOption ''
          renting on Lambda's GPU cloud too (KRATER_COMPUTE_PROVIDERS=vast,lambda; Krater's docs/compute/lambda.md).
          Needs compute.enable and a Krater build with Lambda (patchworklabsorg/krater#119 and #120): an older build
          ignores the provider list and, with KRATER_COMPUTE_MODE off, rents nothing
        '';
        keyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "File holding the Lambda API key (an agenix secret, the bare key). Read into the worker's env only.";
        };
        sshKeyName = lib.mkOption {
          type = lib.types.str;
          default = "";
          example = "krater-staging";
          description = ''
            Name of an SSH key in the Lambda account. Lambda launches need one; nobody logs in with it, so its
            private half can be thrown away.
          '';
        };
      };
      azure = {
        enable = lib.mkEnableOption ''
          renting CPU machines on Microsoft Azure too (KRATER_COMPUTE_PROVIDERS gets `azure`; Krater's
          docs/compute/azure.md). Needs compute.enable and a Krater build with one resource group per Krater
          (patchworklabsorg/krater#359). Each Krater needs Azure's own transfer price cap on /admin/compute too
        '';
        credentialsFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "/run/krater/azure-credentials.json";
          description = ''
            The service principal's login, JSON with tenant_id, client_id, client_secret and subscription_id (an
            agenix secret). Mounted read-only in the worker alone. As partnerSitesFile: a real file at a fixed path
            (`symlink = false`) that uid 999 can read, in a directory only root can enter.
          '';
        };
        resourceGroup = lib.mkOption {
          type = lib.types.str;
          default = "";
          example = "rg-ganymede-sandbox";
          description = ''
            The resource group, made by an admin, that all this Krater's machines go in. The service principal's
            role is on that group alone. Krater deletes what it finds there named like one of its machines' parts,
            so the group is for one Krater only.
          '';
        };
        regions = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "eastus2" ];
          description = "The regions Krater rents in (KRATER_AZURE_REGIONS).";
        };
        builds = lib.mkEnableOption ''
          Krater building teams' definition files itself on Azure (KRATER_COMPUTE_DEFINITION_BUILDER=azure), with the
          jobs' login and resource group. Needs compute.azure.enable and compute.definitionFiles
        '';
      };
      partnerSitesFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/run/krater/partner-sites.json";
        description = ''
          Partner compute's sites file (an agenix secret; Krater's docs/compute/partner.md). Mounted read-only in
          the portal, its settings check and migrations, and the worker. Setting it adds `partner` to
          KRATER_COMPUTE_PROVIDERS and needs compute.enable. Null turns partner compute off.
          The image's user, uid 999, must be able to read the file. Give it a fixed path of its own, a real file
          (`symlink = false`), in a directory that only root can enter, such as ${envDir}. It must exist before Docker
          starts, because Docker starts the portal's container again after a reboot.
        '';
      };
      partnerBusyDir = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/var/lib/krater-partner-busy";
        description = ''
          A folder with a file of busy times for each partner site whose busy source is
          `krater.partner.busy_file:busy` (Krater's docs/compute/partner.md). Mounted read-only where the sites file
          is. Something else writes the files, readable for uid 999. The folder must exist before Docker starts.
          A release doesn't start while such a site's file is missing or wrong, and the follow timer counts that as
          a failed try. Only a release checks it: a worker that restarts by itself with such a file starts nothing
          new on the site, but its running jobs carry on through busy times. Needs partnerSitesFile.
        '';
      };
      definitionFiles = lib.mkEnableOption ''
        jobs from a team's own Apptainer definition file (KRATER_COMPUTE_DEFINITION_FILES; Krater's
        docs/compute/definition-files.md). Needs compute.enable and storage.maxVolumes. Only a provider that runs SIF
        files, such as partner compute, can run such a job
      '';
    };

    extraEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        KRATER_BUDGET_WARN_PERCENT = "80";
      };
      description = "Extra non-secret settings for the portal, worker and migrations.";
    };

    extraHosts = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        "hem.wildebeest-stargazer.ts.net" = "100.67.124.123";
      };
      description = ''
        Host name to address entries for the portal, the worker and the migrations (`--add-host`).
        For a database host name that the host's DNS cannot resolve, such as a tailnet name on a
        host without MagicDNS.
      '';
    };

    deployAuthorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        SSH public keys for the ${prefix}-deploy CI user. Each key may run only the deploy command:
        `ssh ${prefix}-deploy@<host> <full commit SHA>` writes /var/lib/${prefix}/source-rev, then runs
          sudo systemctl start ${prefix}-build
          sudo systemctl restart ${prefix}-web
        and waits for the portal and the worker. `ssh ... ping` only checks the login. No shell, no
        forwarding (`restrict`).
      '';
    };

    backup = {
      beforeDeploy = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Dump the database schema (`schema`) to `dir` with ${prefix}-backup before each follow
          deploy changes source-rev. The portal migrates after the pull or build of the new image, so the
          dump is older than the migration by that time, and does not have what was written in it. A failed
          dump fails the deploy; touch ${stateDir}/skip-backup to deploy once without one. Run a dump by hand with
          `systemctl start ${prefix}-backup`. Restore on the database host with
          `pg_restore --clean --if-exists --schema=<schema> -d <database> <file>`. pg_dump is
          PostgreSQL 18, the version of modules/central-db: it refuses a newer server.
        '';
      };
      schema = lib.mkOption {
        type = lib.types.str;
        default = "krater";
        description = "The schema to dump: the database role's own schema.";
      };
      dir = lib.mkOption {
        type = lib.types.str;
        default = "${stateDir}/backups";
        description = "Where the dumps go (pg_dump custom format, root only).";
      };
      keep = lib.mkOption {
        type = lib.types.ints.positive;
        default = 14;
        description = "How many dumps to keep (one per deploy, not per day). Older ones are deleted after each new dump.";
      };
    };

    follow = {
      branch = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "main";
        description = ''
          Deploy each new commit on this branch of `repo` with no action by hand. A timer
          (${prefix}-follow) reads the head of the branch. When it is new, it writes source-rev,
          builds and restarts ${prefix}-web: the same steps as a CI deploy. null turns it off.
        '';
      };
      requireChecks = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Deploy a commit only after all of its GitHub check runs passed. A commit with no check
          runs waits, and with `registry` set, so does one whose `image` check has not passed.
          Needs `repo` on github.com.
        '';
      };
      ancestorOf = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "main";
        description = ''
          Deploy a commit only when it is on this branch of `repo` too (the GitHub compare API).
          With "main", a commit pushed only to a feature branch never deploys, even with green
          checks. Needs `repo` on github.com.
        '';
      };
    };

    blueGreen = {
      enable = lib.mkEnableOption ''
        deploys with no gap: ${prefix}-web starts each release beside the running one and switches the
        reverse proxy to it once it answers /healthz (see "Blue/green portal" in this module). The proxy
        must send the portal's traffic to `upstream ${prefix}-web { include <upstreamFile>; }`
      '';
      standbyPort = lib.mkOption {
        type = lib.types.port;
        default = defaultPort + 10;
        description = "Loopback host port of the second (green) slot; the first (blue) is `port`.";
      };
      upstreamFile = lib.mkOption {
        type = lib.types.str;
        default = "${stateDir}/nginx-upstream.conf";
        readOnly = true;
        description = "The `server` line of the slot serving now, for an nginx upstream block to include.";
      };
    };

    shellGateway = {
      enable = lib.mkEnableOption ''
        the gateway for shells in running jobs (Krater's docs/compute/shell.md): ${prefix}-gateway, from the
        release the portal serves. The reverse proxy must send exactly `/shell/v1/connect` and
        `/runner/v1/shell` on `domain` to 127.0.0.1:`shellGateway.port`, with WebSocket upgrades. Needs blueGreen
      '';
      port = lib.mkOption {
        type = lib.types.port;
        default = defaultGatewayPort;
        description = "Loopback host port the gateway listens on.";
      };
    };

    traefik = {
      enable = lib.mkEnableOption ''
        a Traefik file-provider fragment (/etc/traefik/conf.d/${prefix}.toml) routing the portal and
        storage hostnames
      '';
      certResolver = lib.mkOption {
        type = lib.types.str;
        default = "cloudflare";
        description = "Name of a cert resolver defined in the host's Traefik static config.";
      };
      middlewares = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "hsts" ];
        description = "Middlewares, by name, defined elsewhere in the same file provider.";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions =
          map
            (name: {
              assertion = cfg.weave.${name} != "";
              message = "patchwork.services.${optName}.weave.${name} must be set";
            })
            [
              "issuer"
              "clientId"
            ]
          ++ [
            {
              assertion = cfg.compute.enable -> cfg.compute.vastKeyFile != null;
              message = "patchwork.services.${optName}.compute.vastKeyFile must be set when compute.enable is true";
            }
            {
              assertion =
                cfg.follow.branch != null && (cfg.follow.requireChecks || cfg.follow.ancestorOf != null)
                -> githubSlug != null;
              message = "patchwork.services.${optName}.follow.requireChecks needs `repo` on https://github.com";
            }
            {
              # The Traefik fragment routes to `port`, which serves only while the blue slot does.
              assertion = cfg.blueGreen.enable -> !cfg.traefik.enable;
              message = "patchwork.services.${optName}.blueGreen needs nginx (upstreamFile), not the traefik fragment";
            }
            {
              assertion =
                cfg.compute.lambda.enable
                -> cfg.compute.enable && cfg.compute.lambda.keyFile != null && cfg.compute.lambda.sshKeyName != "";
              message = "patchwork.services.${optName}.compute.lambda needs compute.enable, keyFile and sshKeyName";
            }
            {
              assertion =
                cfg.compute.azure.enable
                -> cfg.compute.enable && cfg.compute.azure.credentialsFile != null && cfg.compute.azure.resourceGroup != "";
              message = "patchwork.services.${optName}.compute.azure needs compute.enable, credentialsFile and resourceGroup";
            }
            {
              assertion = cfg.compute.azure.builds -> cfg.compute.azure.enable && cfg.compute.definitionFiles;
              message = "patchwork.services.${optName}.compute.azure.builds needs compute.azure.enable and compute.definitionFiles";
            }
            {
              # The gateway reaches the portal through nginx on this host, and each blue/green switch restarts it.
              assertion = cfg.shellGateway.enable -> cfg.blueGreen.enable;
              message = "patchwork.services.${optName}.shellGateway needs blueGreen (nginx in front of the portal)";
            }
            {
              assertion = cfg.compute.enable -> cfg.compute.labelPrefix != null;
              message = "patchwork.services.${optName}.compute.labelPrefix must be set when compute.enable is true";
            }
            {
              assertion = cfg.compute.partnerSitesFile != null -> cfg.compute.enable;
              message = "patchwork.services.${optName}.compute.partnerSitesFile needs compute.enable";
            }
            {
              assertion = cfg.compute.partnerBusyDir != null -> cfg.compute.partnerSitesFile != null;
              message = "patchwork.services.${optName}.compute.partnerBusyDir needs compute.partnerSitesFile";
            }
            {
              # Without the store's size, Krater starts no build.
              assertion = cfg.compute.definitionFiles -> cfg.compute.enable && cfg.storage.maxVolumes > 0;
              message = "patchwork.services.${optName}.compute.definitionFiles needs compute.enable and storage.maxVolumes";
            }
          ];

        # ── State ───────────────────────────────────────────────────────────────
        # /var/lib/<prefix> itself stays 0755 (as in the Weave module) so the deploy user can reach
        # source-rev. Secrets hold tokens: root only.
        systemd.tmpfiles.rules = [
          "d ${secretsDir} 0700 root root -"
        ]
        ++ lib.optionals cfg.blueGreen.enable [
          # nginx needs it to start; the first deploy writes the slot it starts.
          "f ${cfg.blueGreen.upstreamFile} 0644 root root - server 127.0.0.1:${toString cfg.port};"
        ]
        ++ lib.optionals (cfg.deployAuthorizedKeys != [ ]) [
          "f ${revFile} 0644 ${deployUser} users -"
          "z ${revFile} 0644 ${deployUser} users -"
        ];

        # ── Docker network ──────────────────────────────────────────────────────
        systemd.services."${prefix}-network" = {
          description = "Create the ${prefix} Docker network";
          after = [ "docker.service" ];
          wants = [ "docker.service" ];
          partOf = [ "docker.service" ];
          wantedBy = [ "multi-user.target" ];
          startLimitIntervalSec = 0;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = "10s";
            # Not secrets/: StateDirectoryMode is reapplied on every start, and it stays 0700 (tmpfiles
            # rule above).
            StateDirectory = "${prefix} ${prefix}/storage";
            StateDirectoryMode = "0755";
            ExecStart = pkgs.writeShellScript "${prefix}-network-create" ''
              ${dockerBin} network inspect ${prefix} >/dev/null 2>&1 || \
                ${dockerBin} network create ${prefix}
            '';
          };
        };

        # ── Image build ─────────────────────────────────────────────────────────
        # A oneshot of its own, not part of krater-web's start: the first build of the Python
        # dependencies takes minutes, far past a service's start timeout, and a deploy can run it
        # while the old containers keep serving. It pulls CI's image first (`registry`): builds
        # here starved weft, and both sites stopped answering for minutes (2026-11-12). A build from
        # source is the fallback, for commits CI never pushed.
        systemd.services."${prefix}-build" = {
          description = "Pull or build the ${prefix} image";
          after = [
            "docker.service"
            "network-online.target"
          ];
          # No Restart: a deploy needs to see a build fail. ${prefix}-web starts it again on each retry.
          wants = [
            "network-online.target"
            "docker.service"
          ];
          partOf = [ "docker.service" ];
          path = [
            pkgs.git
            pkgs.util-linux
            config.virtualisation.docker.package
          ];
          # The Dockerfile uses BuildKit cache mounts.
          environment.DOCKER_BUILDKIT = "1";
          # A switch must not stop a build that a deploy waits for. The next start uses the new
          # unit anyway.
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = "45min";
            StandardOutput = "journal";
            StandardError = "journal";
            SyslogIdentifier = "${prefix}-build";
            # This unit's own processes (git, the pull) only: the build itself runs in the Docker
            # daemon.
            Nice = 19;
            IOSchedulingClass = "idle";
          };
          script = ''
            set -euo pipefail
            ${resolveImage}
            if docker image inspect "$image" >/dev/null 2>&1; then
              echo "${prefix}: $image is already built"
            ${lib.optionalString (cfg.registry != null) ''
              elif ${pkgs.coreutils}/bin/timeout 10m docker pull ${lib.escapeShellArg cfg.registry}:"$rev"; then
                # CI's image of this commit, if it says so: then it is $image.
                label=$(docker image inspect --format '{{ index .Config.Labels "org.patchworklabs.krater.rev" }}' ${lib.escapeShellArg cfg.registry}:"$rev")
                if [ "$label" = "$rev" ]; then
                  docker tag ${lib.escapeShellArg cfg.registry}:"$rev" "$image"
                  echo "${prefix}: pulled $image from ${cfg.registry}"
                else
                  echo "${prefix}: ${cfg.registry}:$rev is labelled '$label', not $rev; building from source" >&2
                fi
                # Only the tag: the layers stay under $image, and the cleanup below sees one tag.
                docker rmi ${lib.escapeShellArg cfg.registry}:"$rev" >/dev/null
            ''}
            fi
            if ! docker image inspect "$image" >/dev/null 2>&1; then
              # Fetched here rather than handed to `docker build` as a git URL, which would need
              # git inside the Docker daemon's own PATH.
              src=$(mktemp -d)
              trap 'rm -rf "$src"' EXIT
              git -C "$src" init -q
              git -C "$src" fetch -q --depth 1 ${lib.escapeShellArg cfg.repo} "$rev"
              git -C "$src" checkout -q FETCH_HEAD
              # One image build at a time on the host: staging and production share its memory.
              flock /run/krater-docker-build.lock docker build --label "org.patchworklabs.krater.rev=$rev" --tag "$image" "$src"
            fi
            # Drop older builds so the disk doesn't fill. An image a container still runs can't be
            # removed, so the running version survives until after the restart.
            docker image ls ${prefix} --format '{{.Tag}}' | { grep -vx "$rev" || true; } | while read -r tag; do
              docker rmi "${prefix}:$tag" >/dev/null 2>&1 || true
            done
            # BuildKit's cache (the dependency layers) grows with each build. Keep one week of it.
            docker builder prune -f --filter until=168h >/dev/null || true
          '';
        };

        # ── Screenshot storage (SeaweedFS) ──────────────────────────────────────
        systemd.services."${prefix}-storage" = mkContainer {
          name = "storage";
          description = "Krater screenshot storage (SeaweedFS)";
          preStart = [
            (pull cfg.storage.image)
            (writeEnvScript "storage" [
              {
                from = "KRATER_S3_ACCESS_KEY_ID";
                to = "S3_ACCESS_KEY";
              }
              {
                from = "KRATER_S3_SECRET_ACCESS_KEY";
                to = "S3_SECRET_KEY";
              }
            ])
          ];
          start = ''
            exec ${dockerBin} run \
              --name ${prefix}-storage ${unitLogs} \
              --network ${prefix} \
              --publish 127.0.0.1:${toString cfg.storage.port}:8333 \
              --env-file ${envDir}/storage.env \
              --env VOLUME_MAX=${toString cfg.storage.maxVolumes} \
              --volume ${stateDir}/storage:/data \
              --volume ${./storage-start.sh}:/krater/storage-start.sh:ro \
              --entrypoint /bin/sh \
              --restart no \
              ${cfg.storage.image} /krater/storage-start.sh
          '';
        };

        # ── Portal ──────────────────────────────────────────────────────────────
        systemd.services."${prefix}-web" =
          if cfg.blueGreen.enable then
            blueGreenWeb
          else
            mkContainer {
              name = "web";
              description = "Krater web";
              after = [
                "${prefix}-build.service"
                "${prefix}-storage.service"
                "network-online.target"
              ];
              wants = [ "network-online.target" ];
              needs = [
                "${prefix}-build.service"
                "${prefix}-storage.service"
              ];
              # Waiting for the database and running migrations can outlast the default 90s.
              timeoutStart = "10min";
              preStart = [
                (pkgs.writeShellScript "${prefix}-web-prepare" ''
                  set -euo pipefail
                  ${resolveImage}
                  if ! ${dockerBin} image inspect "$image" >/dev/null 2>&1; then
                    echo "${prefix}: $image isn't built; run: systemctl start ${prefix}-build" >&2
                    exit 1
                  fi
                  ${writeAppEnv}
                  ${writeWebEnv}

                  # Check the settings first, so a wrong or missing value in the env file fails the
                  # unit at once with Krater's message, not after a long wait for the database.
                  if ! ${dockerBin} run --rm \
                    --network ${prefix} \
                    ${hostArgs} \
                    --env-file ${envDir}/app.env \
                    ${appArgs} \
                    "$image" \
                    python -c ${settingsCheck}; then
                    echo "${prefix}: the settings are not valid (see the error above). Fix ${cfg.environmentFile} or the module options." >&2
                    exit 1
                  fi

                  # The database is on another host (patchwork_central): wait until a connection works,
                  # from a container like the portal's, so DNS and routing are tested the same way.
                  echo "Waiting for the database..."
                  until ${dockerBin} run --rm \
                    --network ${prefix} \
                    ${hostArgs} \
                    --env-file ${envDir}/app.env \
                    ${appArgs} \
                    "$image" \
                    python -c 'from krater.db import get_engine; get_engine().connect().close()'; do
                    sleep 5
                  done
                  # Migrations, then the screenshot bucket and its CORS rule. Both are idempotent. An
                  # older release on a database a newer one migrated starts without migrating.
                  ${dockerBin} run --rm \
                    --network ${prefix} \
                    ${hostArgs} \
                    --env-file ${envDir}/app.env \
                    ${appArgs} \
                    "$image" \
                    sh -c 'python -c "$1"; s=$?
                      if [ "$s" = 3 ]; then echo "The database is at a newer migration than this release; starting without migrating."
                      elif [ "$s" = 0 ]; then alembic upgrade head || exit 1
                      else exit "$s"; fi
                      python -m krater.storage.ensure_bucket' sh ${dbIsNewer}
                  # Last: the worker starts on this image, and needs the migrated schema.
                  echo "$image" > ${envDir}/image
                '')
              ];
              start = ''
                exec ${dockerBin} run \
                  --name ${prefix}-web ${unitLogs} \
                  --network ${prefix} \
                  ${hostArgs} \
                  --publish 127.0.0.1:${toString cfg.port}:8000 \
                  --env-file ${envDir}/web.env \
                  ${appArgs} \
                  --restart no \
                  "$(cat ${envDir}/image)"
              '';
            };

        # ── Worker ──────────────────────────────────────────────────────────────
        systemd.services."${prefix}-worker" = mkContainer {
          name = "worker";
          description = "Krater worker (procrastinate)";
          # Runs the image and env krater-web just prepared, after its migrations. partOf carries a
          # deploy's `restart krater-web` over to the worker, as in the Weave module; it also stops the worker
          # before krater-web even begins, so under blue/green krater-web restarts it instead, once the new
          # release is healthy (`move_worker`). Until then the old worker goes on starting, watching and ending
          # machines; the migrations only add, so it works on the newer schema. Two tasks at a time, so
          # the minute's compute scheduler pass never waits behind the slow price-history run.
          after = [ "${prefix}-web.service" ];
          # Blue/green: a release that fails to start leaves the old one serving, and the worker must
          # come back (on the old image) rather than wait for a web unit that failed. Not even `wants`: it
          # would start the web unit with each start of the worker, and `after` would wait for its result. At
          # boot multi-user.target starts both, in the order of `after`.
          needs = lib.optional (!cfg.blueGreen.enable) "${prefix}-web.service";
          preStart = [ writeWorkerEnv ];
          # Blue/green: time for a scheduler pass or a price check to finish before the worker stops.
          stopTimeout = if cfg.blueGreen.enable then 120 else null;
          start = ''
            exec ${dockerBin} run \
              --name ${prefix}-worker ${unitLogs} \
              --network ${prefix} \
              ${hostArgs} \
              --env-file ${envDir}/worker.env \
              ${appArgs} \
              ${lib.optionalString azureOn "--mount type=bind,source=${cfg.compute.azure.credentialsFile},target=${azureCredentialsMount},readonly"} \
              --restart no \
              "$(cat ${envDir}/image)" \
              procrastinate --app=krater.worker.app.app worker --concurrency=2
          '';
        };
      }

      # ── Shell gateway ───────────────────────────────────────────────────────
      # Joins a member's `krater ssh` and the runner of their job (Krater's docs/compute/shell.md). It has no
      # database, no volume and no secret, so it gets none of Krater's settings or env files: only its own two
      # variables. Exactly one runs: two would not know each other's sessions.
      #
      # It asks the portal to use up each ticket (POST /shell/v1/accept). The portal is whichever blue/green
      # slot serves now, so the gateway asks it through nginx on this host, at `domain`, like the public does.
      # It is on the host network for that: nginx listens on port 80, which the firewall opens only on the
      # tailnet, and a container on the `${prefix}` bridge network would be refused. It listens on loopback
      # only, and nginx sends it the two paths. No `wants` or `partOf` on the portal: a restart of
      # ${prefix}-web that changes nothing must not end open shells. A new release restarts it (`converge`).
      (lib.mkIf cfg.shellGateway.enable {
        systemd.services."${prefix}-gateway" = mkContainer {
          name = "gateway";
          description = "Krater shell gateway";
          after = [ "${prefix}-web.service" ];
          preStart = [
            (pkgs.writeShellScript "${prefix}-gateway-prepare" ''
              # Written by ${prefix}-web once a release serves. Until then the unit fails and tries again.
              if ! [ -s ${envDir}/image ]; then
                echo "${prefix}: no release serves yet (${envDir}/image)" >&2
                exit 1
              fi
            '')
          ];
          start = ''
            exec ${dockerBin} run \
              --name ${prefix}-gateway ${unitLogs} \
              --network host \
              --add-host ${lib.escapeShellArg "${cfg.domain}:127.0.0.1"} \
              --env KRATER_GATEWAY_PORTAL_URL=http://${cfg.domain} \
              --env KRATER_GATEWAY_LISTEN=127.0.0.1:${toString cfg.shellGateway.port} \
              --restart no \
              "$(cat ${envDir}/image)" \
              /app/gateway/dist/krater-gateway
          '';
        };
      })

      # ── Follow a branch ─────────────────────────────────────────────────────
      # The deploy above, run from a timer on this host: nothing outside needs a way in. A
      # build or a start that fails puts the old source-rev back and starts the old version
      # again. A commit gets ${toString followMaxAttempts} tries, then waits for a new commit
      # (${followFailedFile}; remove it to try again). A manual deploy of another commit holds
      # only until the next run. To keep it, create ${followHoldFile} first.
      # A dump of the schema, before a deploy migrates it. On this host, so not on the database
      # host's disk.
      (lib.mkIf cfg.backup.beforeDeploy {
        systemd.services."${prefix}-backup" = {
          description = "Dump the ${prefix} database schema";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          path = [
            pkgs.coreutils
            pkgs.gnused
            pkgs.findutils
            pkgs.postgresql_18
          ];
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = "15min";
            UMask = "0077";
            StandardOutput = "journal";
            StandardError = "journal";
            SyslogIdentifier = "${prefix}-backup";
          };
          script = ''
            set -euo pipefail
            # SQLAlchemy's URL (postgresql+psycopg://) as a libpq URL.
            url=$(sed -n 's/^KRATER_DATABASE_URL=//p' ${cfg.environmentFile} | tail -n 1 | tr -d '\r' \
              | sed -E 's/^postgresql\+[a-z0-9]+:/postgresql:/')
            # The password goes to libpq in a file, not on the command line where `ps` shows it.
            re='^postgresql://([^:@/]+):([^@]+)@([^:/?]+)(:([0-9]+))?/([^?]+)(\?(.*))?$'
            if ! [[ $url =~ $re ]]; then
              echo "${prefix}-backup: KRATER_DATABASE_URL in ${cfg.environmentFile} is missing or not user:password@host/db" >&2
              exit 1
            fi
            decode() { printf '%b' "''${1//%/\\x}"; }
            export PGUSER PGHOST PGPORT PGDATABASE
            PGUSER=$(decode "''${BASH_REMATCH[1]}")
            pass=$(decode "''${BASH_REMATCH[2]}")
            PGHOST=''${BASH_REMATCH[3]}
            PGPORT=''${BASH_REMATCH[5]:-5432}
            PGDATABASE=$(decode "''${BASH_REMATCH[6]}")
            if [[ ''${BASH_REMATCH[8]} =~ (^|&)sslmode=([a-z-]+) ]]; then export PGSSLMODE=''${BASH_REMATCH[2]}; fi
            # The host may have no DNS for the database host (extraHosts).
            ${lib.concatStringsSep "\n" (
              lib.mapAttrsToList (name: ip: ''
                if [ "$PGHOST" = ${lib.escapeShellArg name} ]; then export PGHOSTADDR=${lib.escapeShellArg ip}; fi
              '') cfg.extraHosts
            )}
            export PGPASSFILE=$(mktemp)
            install -d -m 0700 ${cfg.backup.dir}
            file=${cfg.backup.dir}/${cfg.backup.schema}-$(date -u +%Y%m%dT%H%M%SZ).dump
            trap 'rm -f "$PGPASSFILE" "$file.partial"' EXIT
            # pgpass escapes : and \ in each field.
            esc() { local v=''${1//\\/\\\\}; printf '%s' "''${v//:/\\:}"; }
            printf '*:*:*:*:%s\n' "$(esc "$pass")" > "$PGPASSFILE"
            pg_dump --format=custom --schema=${lib.escapeShellArg cfg.backup.schema} --file="$file.partial"
            mv "$file.partial" "$file"
            echo "${prefix}-backup: $file ($(du -h "$file" | cut -f1))"
            # Newest first; delete all after the first ${toString cfg.backup.keep}.
            ls -1t ${cfg.backup.dir}/*.dump | tail -n +${toString (cfg.backup.keep + 1)} | xargs -r rm -f
          '';
        };
      })

      (lib.mkIf (cfg.follow.branch != null) {
        systemd.services."${prefix}-follow" = {
          description = "Deploy the head of ${cfg.follow.branch} to ${prefix}";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          # A switch must not stop a deploy in the middle of its build.
          restartIfChanged = false;
          path = [
            pkgs.coreutils
            pkgs.curl
            pkgs.git
            pkgs.jq
            config.systemd.package
          ];
          serviceConfig = {
            Type = "oneshot";
            # The build can take 45 minutes (${prefix}-build).
            TimeoutStartSec = "1h";
            StandardOutput = "journal";
            StandardError = "journal";
            SyslogIdentifier = "${prefix}-follow";
          };
          script = ''
            set -euo pipefail
            if [ -e ${followHoldFile} ]; then
              echo "held: ${followHoldFile} exists"
              exit 0
            fi
            remote=$(git ls-remote ${lib.escapeShellArg cfg.repo} ${lib.escapeShellArg "refs/heads/${cfg.follow.branch}"} | cut -f1)
            if ! [[ $remote =~ ^[0-9a-f]{40}$ ]]; then
              echo "cannot read the head of ${cfg.follow.branch}" >&2
              exit 1
            fi
            # One deploy at a time: the CI deploy command takes the same lock.
            exec 8<> ${revFile}
            if ! ${pkgs.util-linux}/bin/flock --nonblock 8; then
              echo "another deploy is running"
              exit 0
            fi
            current=$(tr -d '[:space:]' < ${revFile} 2>/dev/null || true)
            if [ "''${current:-${cfg.rev}}" = "$remote" ]; then
              exit 0
            fi
            # "<sha> <failed runs>". A build can fail for a short time (network, memory).
            read -r failedRev failedRuns 2>/dev/null < ${followFailedFile} || true
            if [ "''${failedRev:-}" = "$remote" ] && [ "''${failedRuns:-0}" -ge ${toString followMaxAttempts} ]; then
              echo "$remote failed ${toString followMaxAttempts} times; waiting for a new commit on ${cfg.follow.branch}" >&2
              exit 1
            fi
            failed() {
              runs=1
              if [ "''${failedRev:-}" = "$remote" ]; then
                runs=$((''${failedRuns:-0} + 1))
              fi
              echo "$remote $runs" > ${followFailedFile}
            }
            # Back to the commit that ran before. An empty source-rev means the `rev` fallback.
            restore() {
              if [ -n "$current" ]; then
                echo "$current" > ${revFile}
              else
                : > ${revFile}
              fi
            }
            ${lib.optionalString cfg.follow.requireChecks ''
              checks=$(curl -fsS -H 'Accept: application/vnd.github+json' \
                "https://api.github.com/repos/${toString githubSlug}/commits/$remote/check-runs?per_page=100" \
                | jq -r '
                    if .total_count == 0 or any(.check_runs[]; .status != "completed") then "pending"
                    elif all(.check_runs[]; .conclusion == "success" or .conclusion == "skipped" or .conclusion == "neutral") then
                      ${
                        # The merge queue tests a commit before it is on main, and skips its image. Until
                        # the push run starts, those green checks are the only ones on the commit.
                        if cfg.registry == null then
                          ''"success"''
                        else
                          ''if any(.check_runs[]; .name == "image" and .conclusion == "success") then "success" else "no image" end''
                      }
                    else "failure" end')
              if [ "$checks" = pending ]; then
                echo "$remote: checks are not done yet"
                exit 0
              fi
              if [ "$checks" = "no image" ]; then
                echo "$remote: checks passed, but CI has not built its image yet. CI builds one only for the tip of a push to main. To deploy a commit without one, write it to ${revFile}, start ${prefix}-build and restart ${prefix}-web"
                exit 0
              fi
              # Not recorded in ${followFailedFile}: a check that is run again and passes
              # deploys the commit on the next run.
              if [ "$checks" != success ]; then
                echo "$remote: a check failed; not deploying it" >&2
                exit 1
              fi
            ''}
            ${lib.optionalString (cfg.follow.ancestorOf != null) ''
              # "behind" or "identical": $remote is on ${cfg.follow.ancestorOf}.
              onBranch=$(curl -fsS -H 'Accept: application/vnd.github+json' \
                "https://api.github.com/repos/${toString githubSlug}/compare/${cfg.follow.ancestorOf}...$remote" \
                | jq -r '.status')
              if [ "$onBranch" != behind ] && [ "$onBranch" != identical ]; then
                echo "$remote is not on ${cfg.follow.ancestorOf} ($onBranch); not deploying it" >&2
                exit 1
              fi
            ''}
            echo "deploying $remote (was ''${current:-${cfg.rev}})"
            ${lib.optionalString cfg.backup.beforeDeploy ''
              # The dump comes before source-rev changes: ${prefix}-web can start by itself at any time (its
              # retry, a reboot), and then migrates the database to the release in source-rev. A failed dump
              # counts as a failed deploy (3 tries). ${skipBackupFile} skips the dump until a build succeeds.
              skipped=""
              if [ -e ${skipBackupFile} ]; then
                skipped=1
                echo "WARNING: $remote deploys with NO database dump (${skipBackupFile} was set)" >&2
              elif ! systemctl start ${prefix}-backup; then
                failed
                echo "$remote: the database dump failed; not deploying it. To deploy without one: touch ${skipBackupFile}" >&2
                exit 1
              fi
            ''}
            echo "$remote" > ${revFile}
            if ! systemctl start ${prefix}-build; then
              restore
              failed
              echo "$remote did not build; the running version stays" >&2
              exit 1
            fi
            ${lib.optionalString cfg.backup.beforeDeploy ''
              if [ -n "$skipped" ]; then rm -f ${skipBackupFile}; fi
            ''}
            ${readWorkerStopped}
            if [ -n "$workerStopped" ]; then
              echo "${prefix}-worker is stopped and stays stopped"
            fi
            ${lib.optionalString cfg.blueGreen.enable ''
              oldWorker=$(systemctl show --property InvocationID --value ${prefix}-worker)
            ''}
            if ! systemctl restart ${prefix}-web; then
              # ${if cfg.blueGreen.enable then "The old version still runs; put its release back." else "The old container is gone already, so start the old version again."}
              restore
              failed
              echo "$remote did not start; starting ''${current:-${cfg.rev}} again" >&2
              systemctl restart ${prefix}-web || true
              exit 1
            fi
            # The worker restarts with web, unless it is stopped. /healthz/worker answers 200 only while the worker beats, so both
            # answering 200 means the new version runs.
            ${lib.optionalString cfg.blueGreen.enable ''
              # Blue/green: the slot ${prefix}-web just made the one serving.
              if [ "$(cat ${activeFile} 2>/dev/null)" = green ]; then port=${toString cfg.blueGreen.standbyPort}; else port=${toString cfg.port}; fi
              # The old worker ran until a moment ago, and its last beat counts for minutes. So the new one
              # must have beaten itself: another run of the unit, and a beat since that run began. It beats
              # once a minute, after the old one's tasks end (up to 2 minutes) and its own start.
              new_worker_beats() {
                [ "$(systemctl is-active ${prefix}-worker)" = active ] || return 1
                [ "$(systemctl show --property InvocationID --value ${prefix}-worker)" != "$oldWorker" ] || return 1
                since=$(date -d "$(systemctl show --property ActiveEnterTimestamp --value ${prefix}-worker)" +%s)
                beat=$(curl -fsS "http://127.0.0.1:$port/healthz/worker" | jq -r '.last_heartbeat // empty')
                [ -n "$beat" ] && [ "$(date -d "$beat" +%s)" -ge "$since" ]
              }
            ''}
            for _ in $(seq 1 ${if cfg.blueGreen.enable then "180" else "60"}); do
              sleep 2
              if curl -fsS -o /dev/null http://127.0.0.1:${healthPort}/healthz \
                && { [ -n "$workerStopped" ] || ${
                  if cfg.blueGreen.enable then
                    "new_worker_beats"
                  else
                    "curl -fsS -o /dev/null http://127.0.0.1:${healthPort}/healthz/worker"
                }; }; then
                echo "$remote is live"
                exit 0
              fi
            done
            restore
            failed
            echo "$remote did not stay up; starting ''${current:-${cfg.rev}} again" >&2
            systemctl restart ${prefix}-web || true
            exit 1
          '';
        };

        systemd.timers."${prefix}-follow" = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*:0/5";
            RandomizedDelaySec = "1min";
          };
        };
      })

      # ── CI deploy user ──────────────────────────────────────────────────────────
      (lib.mkIf (cfg.deployAuthorizedKeys != [ ]) {
        users.users.${deployUser} = {
          isNormalUser = true;
          group = "users";
          shell = pkgs.bash;
          openssh.authorizedKeys.keys = map (
            key: ''restrict,command="${deployCommand}" ${key}''
          ) cfg.deployAuthorizedKeys;
        };
        security.sudo.extraRules = [
          {
            users = [ deployUser ];
            commands = [
              {
                command = "/run/current-system/sw/bin/systemctl start ${prefix}-build";
                options = [ "NOPASSWD" ];
              }
              {
                command = "/run/current-system/sw/bin/systemctl restart ${prefix}-web";
                options = [ "NOPASSWD" ];
              }
            ];
          }
        ];
      })

      # ── Traefik ───────────────────────────────────────────────────────────────
      # With compute on, rented machines call the portal's runner API (/runner/v1/) and the storage
      # hostname: never put either behind a browser challenge.
      (lib.mkIf cfg.traefik.enable {
        environment.etc."traefik/conf.d/${prefix}.toml".source =
          let
            router = host: service: {
              rule = "Host(`${host}`)";
              entryPoints = [ "websecure" ];
              tls.certResolver = cfg.traefik.certResolver;
              inherit (cfg.traefik) middlewares;
              inherit service;
            };
            backend = port: {
              loadBalancer.servers = [ { url = "http://127.0.0.1:${toString port}"; } ];
            };
          in
          (pkgs.formats.toml { }).generate "${prefix}.toml" {
            http = {
              routers = {
                ${prefix} = router cfg.domain prefix;
                "${prefix}-storage" = router cfg.storage.domain "${prefix}-storage";
              };
              services = {
                ${prefix} = backend cfg.port;
                "${prefix}-storage" = backend cfg.storage.port;
              };
            };
          };
      })
    ]
  );
}
