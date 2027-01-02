# Evaluates weft (hosts/weft) as it is: Krater staging on (its Weave client id
# and env file exist), Krater production as hosts/weft/krater-production.nix sets it.
# Checks the units, the nginx routes and the alastor edge routes. Then turns
# staging off, and production on with a placeholder id, to check both
# switches, and checks the database schema for both values of the production
# switch. No VM: the containers need GitHub, hem and the Krater image.
#   nix build .#checks.<system>.krater-weft
{
  pkgs,
  nixosSystem,
  weft,
  skein,
  hem,
  hank,
  edgeModule,
}:
let
  inherit (pkgs) lib;
  # weft as deployed: staging on, production off.
  on = weft.config;
  off =
    (weft.extendModules {
      modules = [ { patchwork.services.krater.enable = lib.mkForce false; } ];
    }).config;
  # Partner compute turned on in the module, with or without staging's secret.
  partnerSites = "/run/krater/partner-sites.json";
  partner =
    (weft.extendModules {
      modules = [
        {
          patchwork.services.krater.compute = {
            partnerSitesFile = lib.mkForce partnerSites;
            definitionFiles = lib.mkForce true;
          };
        }
      ];
    }).config.systemd.services;
  hasPartnerSites = builtins.pathExists ../secrets/krater-staging-partner-sites.age;
  # The same in production, whose sites file is its own.
  prodPartnerSites = "/run/krater-prod/partner-sites.json";
  prodPartner =
    (weft.extendModules {
      modules = [
        {
          patchwork.services.krater-production = {
            enable = lib.mkForce true;
            weave.clientId = lib.mkForce "test-prod-client-id";
            compute.partnerSitesFile = lib.mkForce prodPartnerSites;
            compute.partnerBusyDir = lib.mkForce "/var/lib/krater-partner-busy";
            compute.definitionFiles = lib.mkForce true;
          };
        }
      ];
    }).config.systemd.services;
  hasProdPartnerSites = switchFile && builtins.pathExists ../secrets/krater-partner-sites.age;
  schemaFor = (import ../hosts/central-db-schema.nix).schemaFor;
  schemaOff = schemaFor false;
  schemaOn = schemaFor true;
  switchFile = (import ../hosts/weft/krater-production.nix).enable;
  prod =
    (weft.extendModules {
      modules = [
        {
          patchwork.services.krater-production = {
            enable = lib.mkForce true;
            weave.clientId = lib.mkForce "test-prod-client-id";
          };
        }
      ];
    }).config;
  # Production with the shell gateway on, and staging with it but without blue/green, which it needs.
  prodGateway =
    (weft.extendModules {
      modules = [
        {
          patchwork.services.krater-production = {
            enable = lib.mkForce true;
            weave.clientId = lib.mkForce "test-prod-client-id";
            shellGateway.enable = true;
          };
        }
      ];
    }).config;
  gatewayNoBlueGreen =
    (weft.extendModules {
      modules = [ { patchwork.services.krater.blueGreen.enable = lib.mkForce false; } ];
    }).config;
  # The vhost's locations: the portal's, and the gateway's two exact paths, nothing more.
  gatewayPaths = [
    "= /runner/v1/shell"
    "= /shell/v1/connect"
  ];
  gatewayLocationsOk =
    vhost: port:
    lib.attrNames vhost.locations == [ "/" ] ++ gatewayPaths
    && lib.all (
      p:
      let
        l = vhost.locations.${p};
      in
      l.proxyPass == "http://127.0.0.1:${toString port}"
      && l.proxyWebsockets
      # proxyWebsockets' headers drop the inherited ones, so the location sets them again.
      && lib.hasInfix "proxy_set_header Host $host;" l.extraConfig
      && lib.hasInfix "proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;" l.extraConfig
      && lib.hasInfix "proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;" l.extraConfig
      && lib.hasInfix "proxy_read_timeout 120s;" l.extraConfig
    ) gatewayPaths;
  mkEdge =
    extra:
    (nixosSystem {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        edgeModule
        extra
        {
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "nodev";
            fsType = "ext4";
          };
          system.stateVersion = "26.05";
        }
      ];
    }).config;
  edge = mkEdge { };
  edgeOff = mkEdge { patchwork.edge.kraterProduction = false; };
  edgeOffToml = edgeOff.environment.etc."traefik/conf.d/patchwork.toml".source;
  edgeProd = mkEdge { patchwork.edge.kraterProduction = true; };
  edgeAlert = mkEdge { patchwork.edge.kraterEdgeAlertWebhookFile = "/run/agenix/krater-edge-alert"; };
  edgeProdToml = edgeProd.environment.etc."traefik/conf.d/patchwork.toml".source;
  units = on.systemd.units;
  pvc = prod.systemd.services;
  pvhosts = prod.services.nginx.virtualHosts;
  svc = on.systemd.services;
  stash = hank.config.patchwork.services.stash;
  stashSvc = hank.config.systemd.services;
  kraterProd = on.patchwork.services.krater-production;
  vhosts = on.services.nginx.virtualHosts;
  edgeToml = edge.environment.etc."traefik/conf.d/patchwork.toml".source;
  checks = {
    "staging is on by default" = on.patchwork.services.krater.enable;
    "staging secret by default" = on.age.secrets ? krater-staging-env;
    "staging client id is set" = on.patchwork.services.krater.weave.clientId != "";
    "staging pins hem" =
      on.patchwork.services.krater.extraHosts."hem.wildebeest-stargazer.ts.net" == "100.67.124.123";
    "no krater unit while off" = !(off.systemd.units ? "krater-web.service");
    "no krater vhost while off" = !(off.services.nginx.virtualHosts ? krater);
    "catch-all vhost" =
      on.services.nginx.virtualHosts.catch-all.default
      && on.services.nginx.virtualHosts.catch-all.locations."/".return == "444";
    "catch-all stays while krater is off" = off.services.nginx.virtualHosts ? catch-all;
    "web unit exists" = units ? "krater-web.service";
    "worker unit exists" = units ? "krater-worker.service";
    "storage unit exists" = units ? "krater-storage.service";
    "build unit exists" = units ? "krater-build.service";
    "no traefik fragment on weft" = !(on.environment.etc ? "traefik/conf.d/krater.toml");
    "portal vhost" =
      vhosts.krater.serverName == "krater-staging.patchworklabs.org"
      && vhosts.krater.locations."/".proxyPass == "http://krater-web";
    # Staging deploys blue/green: nginx reads the serving slot from a file each deploy switches.
    "staging is blue/green" =
      on.patchwork.services.krater.blueGreen.enable
      && lib.hasInfix "upstream krater-web {" on.services.nginx.appendHttpConfig
      && lib.hasInfix "include /var/lib/krater/nginx-upstream.conf;" on.services.nginx.appendHttpConfig
      && on.services.nginx.enableReload
      && svc.krater-web.serviceConfig.Type == "oneshot"
      && svc.krater-web.serviceConfig.RemainAfterExit
      && lib.elem "f /var/lib/krater/nginx-upstream.conf 0644 root root - server 127.0.0.1:3010;" on.systemd.tmpfiles.rules
      # A release that fails leaves the old one serving; the worker comes back without it.
      && !(lib.elem "krater-web.service" svc.krater-worker.requires)
      && !(lib.elem "krater-web.service" svc.krater-worker.wants)
      && lib.elem "krater-web.service" svc.krater-worker.after
      && lib.elem "multi-user.target" svc.krater-worker.wantedBy
      && lib.elem "multi-user.target" svc.krater-web.wantedBy
      # With partOf, a deploy would stop the worker before the new release even starts.
      && !(lib.elem "krater-web.service" svc.krater-worker.partOf)
      && svc.krater-worker.serviceConfig.TimeoutStopSec == 150;
    # Production deploys the same way, with its own upstream, state directory and ports.
    "production is blue/green" =
      prod.patchwork.services.krater-production.blueGreen.enable
      && prod.patchwork.services.krater-production.blueGreen.standbyPort == 3022
      && lib.hasInfix "upstream krater-prod-web {" prod.services.nginx.appendHttpConfig
      && lib.hasInfix "include /var/lib/krater-prod/nginx-upstream.conf;" prod.services.nginx.appendHttpConfig
      && prod.services.nginx.enableReload
      && pvc.krater-prod-web.serviceConfig.Type == "oneshot"
      && pvc.krater-prod-web.serviceConfig.RemainAfterExit
      && lib.elem "f /var/lib/krater-prod/nginx-upstream.conf 0644 root root - server 127.0.0.1:3012;" prod.systemd.tmpfiles.rules
      && !(lib.elem "krater-prod-web.service" pvc.krater-prod-worker.requires)
      && !(lib.elem "krater-prod-web.service" pvc.krater-prod-worker.wants)
      && lib.elem "krater-prod-web.service" pvc.krater-prod-worker.after
      && lib.elem "multi-user.target" pvc.krater-prod-worker.wantedBy
      && lib.elem "multi-user.target" pvc.krater-prod-web.wantedBy
      && !(lib.elem "krater-prod-web.service" pvc.krater-prod-worker.partOf)
      && pvc.krater-prod-worker.serviceConfig.TimeoutStopSec == 150;
    # The shell gateway (Krater's docs/compute/shell.md): staging only, on loopback, through nginx.
    "staging runs the shell gateway" =
      on.patchwork.services.krater.shellGateway.enable
      && on.patchwork.services.krater.shellGateway.port == 3014
      && units ? "krater-gateway.service"
      && lib.elem "multi-user.target" svc.krater-gateway.wantedBy
      && svc.krater-gateway.serviceConfig.Restart == "always"
      && lib.elem "krater-web.service" svc.krater-gateway.after
      # A restart of the portal that changes nothing must not end open shells.
      && !(lib.elem "krater-web.service" svc.krater-gateway.wants)
      && !(lib.elem "krater-web.service" svc.krater-gateway.partOf)
      && !(lib.elem "krater-web.service" svc.krater-gateway.requires);
    "staging sends the gateway its two paths only" = gatewayLocationsOk vhosts.krater 3014;
    "production has no shell gateway" =
      !on.patchwork.services.krater-production.shellGateway.enable
      && !prod.patchwork.services.krater-production.shellGateway.enable
      && !(prod.systemd.units ? "krater-prod-gateway.service")
      && lib.attrNames pvhosts.krater-prod.locations == [ "/" ];
    "a production gateway has its own port" =
      prodGateway.patchwork.services.krater-production.shellGateway.port == 3015
      && prodGateway.systemd.units ? "krater-prod-gateway.service"
      && gatewayLocationsOk prodGateway.services.nginx.virtualHosts.krater-prod 3015;
    "the shell gateway needs blue/green" = lib.any (
      a: !a.assertion && lib.hasInfix "shellGateway needs blueGreen" a.message
    ) gatewayNoBlueGreen.assertions;
    "storage vhost" =
      vhosts.krater-storage.serverName == "krater-staging-storage.patchworklabs.org"
      && vhosts.krater-storage.locations."/".proxyPass == "http://127.0.0.1:3011";
    "storage has no body limit" =
      lib.hasInfix "client_max_body_size 0;"
        vhosts.krater-storage.locations."/".extraConfig;
    "nginx passes alastor's proto" =
      lib.hasInfix "X-Forwarded-Proto $http_x_forwarded_proto" on.services.nginx.commonHttpConfig;
    "port 80 only on the tailnet" =
      lib.elem 80 on.networking.firewall.interfaces.tailscale0.allowedTCPPorts
      && !(lib.elem 80 on.networking.firewall.allowedTCPPorts);
    "weave staging issuer" =
      on.patchwork.services.krater.weave.issuer == "https://weave-staging.patchworklabs.org";
    "trusted proxy count: Cloudflare, Traefik, nginx" =
      on.patchwork.services.krater.extraEnv.KRATER_TRUSTED_PROXY_COUNT == "3";
    "no real_ip rewrite on weft" = !(lib.hasInfix "real_ip_header" on.services.nginx.commonHttpConfig);
    "nginx appends to X-Forwarded-For" =
      lib.hasInfix "X-Forwarded-For $proxy_add_x_forwarded_for" on.services.nginx.commonHttpConfig;
    # Staging's events go to Quilt staging only, so they never land in the real books; production's go to
    # production Quilt.
    "staging events go to Quilt staging" =
      on.patchwork.services.krater.extraEnv.KRATER_QUILT_URL == "https://quilt-staging.patchworklabs.org";
    "production events go to production Quilt" =
      prod.patchwork.services.krater-production.extraEnv.KRATER_QUILT_URL
      == "https://quilt.patchworklabs.org";
    # The same split for Stash: staging archives go to Stash staging only.
    "staging archives go to Stash staging" =
      on.patchwork.services.krater.extraEnv.KRATER_STASH_URL == "https://stash-staging.patchworklabs.org";
    "production archives go to production Stash" =
      prod.patchwork.services.krater-production.extraEnv.KRATER_STASH_URL
      == "https://stash.patchworklabs.org";
    "both keep completed projects' results" =
      on.patchwork.services.krater.extraEnv.KRATER_RESULT_ARCHIVE_ENABLED == "true"
      && prod.patchwork.services.krater-production.extraEnv.KRATER_RESULT_ARCHIVE_ENABLED == "true";
    # The way back: Stash staging signs events to Krater staging. Both hosts
    # load one file, and Stash knows Krater by its Weave client id.
    "Stash staging sends events to Krater staging" =
      stash.staging.extraEnv.EVENTS_CLIENTS == "krater"
      && stash.staging.extraEnv.EVENTS_KRATER_CLIENT_ID == on.patchwork.services.krater.weave.clientId
      &&
        stash.staging.extraEnv.EVENTS_KRATER_URL
        == "https://${on.patchwork.services.krater.domain}/stash/events";
    "Stash staging and Krater staging load the same events secret" =
      hank.config.age.secrets.stash-krater-events-staging.file
      == on.age.secrets.stash-krater-events-staging.file
      && stash.staging.extraEnvironmentFiles == [ "/run/agenix/stash-krater-events-staging" ]
      &&
        on.patchwork.services.krater.webEnvironmentFiles == [ "/run/agenix/stash-krater-events-staging" ];
    # The same for production. `on`, not `prod`: `prod` has a placeholder client id.
    "production Stash sends events to production Krater" =
      stash.extraEnv.EVENTS_CLIENTS == "krater"
      && stash.extraEnv.EVENTS_KRATER_CLIENT_ID == kraterProd.weave.clientId
      && stash.extraEnv.EVENTS_KRATER_URL == "https://${kraterProd.domain}/stash/events";
    "production Stash and production Krater load the same events secret" =
      hank.config.age.secrets.stash-krater-events.file == prod.age.secrets.stash-krater-events.file
      && stash.extraEnvironmentFiles == [ "/run/agenix/stash-krater-events" ]
      && kraterProd.webEnvironmentFiles == [ "/run/agenix/stash-krater-events" ];
    # A new secret must reach both sides. A side that does not restart keeps the old one, and
    # Krater then refuses every event.
    "a new events secret restarts both sides" =
      let
        restartsWith =
          file: units: lib.all (u: lib.elem (builtins.hashFile "sha256" file) u.restartTriggers) units;
      in
      restartsWith ../secrets/stash-krater-events.age [
        stashSvc.stash-web
        stashSvc.stash-worker
        pvc.krater-prod-web
      ]
      && restartsWith ../secrets/stash-krater-events-staging.age [
        stashSvc.stash-staging-web
        stashSvc.stash-staging-worker
        svc.krater-web
      ];
    # A staging event must never count in production, or the reverse. The hashes catch a copied
    # file only: the same value encrypted again has another hash.
    "staging and production share no events setting" =
      let
        files = hank.config.age.secrets;
      in
      builtins.hashFile "sha256" files.stash-krater-events.file
      != builtins.hashFile "sha256" files.stash-krater-events-staging.file
      && lib.intersectLists stash.extraEnvironmentFiles stash.staging.extraEnvironmentFiles == [ ]
      &&
        lib.intersectLists kraterProd.webEnvironmentFiles on.patchwork.services.krater.webEnvironmentFiles
        == [ ]
      && stash.extraEnv.EVENTS_KRATER_CLIENT_ID != stash.staging.extraEnv.EVENTS_KRATER_CLIENT_ID
      && stash.extraEnv.EVENTS_KRATER_URL != stash.staging.extraEnv.EVENTS_KRATER_URL;
    # Job images stay on SeaweedFS, in the bucket that the other files leave.
    "staging moves only the jobs' files to its own R2 bucket" =
      let
        krater = on.patchwork.services.krater;
        env = krater.extraEnv;
      in
      env.KRATER_COMPUTE_S3_BUCKET == "krater-staging-compute"
      && env.KRATER_COMPUTE_IMAGE_S3_BUCKET == "krater-compute"
      && (env.KRATER_COMPUTE_S3_OLD_BUCKET or "krater-compute") == "krater-compute"
      && lib.elem (env.KRATER_COMPUTE_S3_MOVE or "") [
        ""
        "old"
        "new"
      ]
      &&
        krater.extraEnvironmentFiles == [
          "/run/agenix/krater-staging-r2"
          "/run/agenix/krater-r2-endpoint"
        ]
      && on.age.secrets.krater-staging-r2.file == ../secrets/krater-staging-r2.age
      && on.age.secrets.krater-r2-endpoint.file == ../secrets/krater-r2-endpoint.age
      && lib.elem (builtins.hashFile "sha256" ../secrets/krater-staging-r2.age) svc.krater-web.restartTriggers
      && lib.elem (builtins.hashFile "sha256" ../secrets/krater-r2-endpoint.age) svc.krater-web.restartTriggers;
    "production moves only the jobs' files to its own R2 bucket, with its own login" =
      let
        env = kraterProd.extraEnv;
        psvc = prod.systemd.services;
      in
      env.KRATER_COMPUTE_S3_BUCKET == "krater-production-compute"
      && env.KRATER_COMPUTE_S3_BUCKET != on.patchwork.services.krater.extraEnv.KRATER_COMPUTE_S3_BUCKET
      && env.KRATER_COMPUTE_IMAGE_S3_BUCKET == "krater-compute"
      && (env.KRATER_COMPUTE_S3_OLD_BUCKET or "krater-compute") == "krater-compute"
      && lib.elem (env.KRATER_COMPUTE_S3_MOVE or "") [
        ""
        "old"
        "new"
      ]
      &&
        kraterProd.extraEnvironmentFiles == [
          "/run/agenix/krater-r2"
          "/run/agenix/krater-r2-endpoint"
        ]
      && prod.age.secrets.krater-r2.file == ../secrets/krater-r2.age
      && prod.age.secrets.krater-r2-endpoint.file == ../secrets/krater-r2-endpoint.age
      && lib.intersectLists kraterProd.extraEnvironmentFiles [ "/run/agenix/krater-staging-r2" ] == [ ]
      && lib.elem (builtins.hashFile "sha256" ../secrets/krater-r2.age) psvc.krater-prod-web.restartTriggers
      && lib.elem (builtins.hashFile "sha256" ../secrets/krater-r2-endpoint.age) psvc.krater-prod-web.restartTriggers;
    # Images and models stop at 70%, so checkpoints keep 30% of the store.
    "production keeps room for checkpoints" =
      let
        env = kraterProd.extraEnv;
      in
      env.KRATER_COMPUTE_IMAGE_RESERVE_PERCENT == "30"
      &&
        lib.toInt env.KRATER_COMPUTE_MODEL_STORE_PERCENT
        <= 100 - lib.toInt env.KRATER_COMPUTE_IMAGE_RESERVE_PERCENT;
    "staging shows the staging marker" = on.patchwork.services.krater.extraEnv.KRATER_STAGING == "true";
    "production has no staging marker" =
      !(prod.patchwork.services.krater-production.extraEnv ? KRATER_STAGING);
    "staging expects alastor's edge ping" =
      on.patchwork.services.krater.extraEnv.KRATER_EDGE_PING_EXPECTED == "true";
    "production expects alastor's edge ping" =
      prod.patchwork.services.krater-production.extraEnv.KRATER_EDGE_PING_EXPECTED == "true";
    "staging label prefix" = on.patchwork.services.krater.compute.labelPrefix == "krater-staging-";
    # Each deployment rents with its own Vast key, never the other's.
    "staging compute uses its own key" =
      on.patchwork.services.krater.compute.enable
      && on.patchwork.services.krater.compute.vastKeyFile == "/run/agenix/krater-staging-vast-key"
      &&
        on.patchwork.services.krater.projectSecretsKeyFile
        == "/run/agenix/krater-staging-project-secrets-key";
    # Partner compute and definition files wait for the secret, in each deployment for its own.
    "staging partner compute follows its secret" =
      on.patchwork.services.krater.compute.partnerSitesFile
      == (if hasPartnerSites then partnerSites else null)
      && on.patchwork.services.krater.compute.definitionFiles == hasPartnerSites
      && (on.age.secrets ? krater-staging-partner-sites) == hasPartnerSites
      &&
        (on.patchwork.services.krater.extraEnv.KRATER_COMPUTE_IMAGE_RESERVE_PERCENT or null)
        == (if hasPartnerSites then "70" else null);
    # Before agenix writes the sites file into it, /run/krater is root's own.
    "the sites file's directory is private first" =
      let
        scripts = on.system.activationScripts;
      in
      (scripts ? krater-run-dir) == hasPartnerSites
      && lib.elem "krater-run-dir" scripts.agenixInstall.deps == hasPartnerSites
      && (
        !hasPartnerSites
        || lib.hasInfix "install -d -m 0700 -o root -g root /run/krater" scripts.krater-run-dir.text
      );
    "production partner compute follows its own secret" =
      on.patchwork.services.krater-production.compute.partnerSitesFile
      == (if hasProdPartnerSites then prodPartnerSites else null)
      && on.patchwork.services.krater-production.compute.definitionFiles == hasProdPartnerSites
      && (on.age.secrets ? krater-partner-sites) == hasProdPartnerSites
      && (on.system.activationScripts ? krater-prod-run-dir) == hasProdPartnerSites
      &&
        lib.elem "krater-prod-run-dir" on.system.activationScripts.agenixInstall.deps == hasProdPartnerSites
      && (
        !hasProdPartnerSites
        || lib.hasInfix "install -d -m 0700 -o root -g root /run/krater-prod" on.system.activationScripts.krater-prod-run-dir.text
      );
    # Never staging's file, whatever is on.
    "each deployment has its own partner sites" =
      !hasProdPartnerSites
      || on.age.secrets.krater-partner-sites.file != on.age.secrets.krater-staging-partner-sites.file;
    "storage volume limit" =
      on.patchwork.services.krater.storage.maxVolumes == 150
      && prod.patchwork.services.krater-production.storage.maxVolumes == 250;
    # Each of these follows the switch file: on and off are both valid states.
    "krater is on skein only with the switch" =
      (skein.config.patchwork.centralDb.apps ? krater) == switchFile;
    "production follows the switch file" = on.patchwork.services.krater-production.enable == switchFile;
    "production unit follows the switch file" = (units ? "krater-prod-web.service") == switchFile;
    "production vhost follows the switch file" = (vhosts ? krater-prod) == switchFile;
    "production secret follows the switch file" = (on.age.secrets ? krater-env) == switchFile;
    "edge default follows the switch file" = edge.patchwork.edge.kraterProduction == switchFile;
    # Krater holds actions on silent runners when this ping stops arriving.
    "edge pings krater every minute" =
      edgeOff.systemd.timers.krater-edge-ping.timerConfig.OnCalendar == "minutely"
      && lib.hasInfix "krater-staging.patchworklabs.org/healthz/edge" edgeOff.systemd.services.krater-edge-ping.script
      && !(lib.hasInfix "//krater.patchworklabs.org" edgeOff.systemd.services.krater-edge-ping.script);
    # Without it, a deploy that restarts Traefik on alastor can roll back.
    "one missed edge ping doesn't fail its unit" =
      let
        parts = lib.splitString "status=1" edgeOff.systemd.services.krater-edge-ping.script;
      in
      lib.length parts == 2 && lib.hasSuffix "[ \"$failed\" -lt 3 ] || " (lib.head parts);
    # Krater can't say it's down: alastor's ping does, once its webhook is set.
    "edge alert off without its webhook" =
      edgeOff.patchwork.edge.kraterEdgeAlertWebhookFile == null
      && !(edgeOff.systemd.services.krater-edge-ping.serviceConfig ? LoadCredential);
    "edge alert reads its webhook" =
      edgeAlert.systemd.services.krater-edge-ping.serviceConfig.LoadCredential
      == [ "webhook:/run/agenix/krater-edge-alert" ]
      && edgeAlert.systemd.services.krater-edge-ping.serviceConfig.StateDirectory == "krater-edge-ping"
      && lib.hasInfix "rotating_light" edgeAlert.systemd.services.krater-edge-ping.script;
    "edge pings production while its routes are on" =
      lib.hasInfix "https://krater.patchworklabs.org/healthz/edge" edgeProd.systemd.services.krater-edge-ping.script;
    "switch off: krater only on hem" =
      !(schemaOff.central.apps ? krater) && schemaOff.central.stagingOnlyApps ? krater;
    "switch on: krater on skein and on hem" =
      schemaOn.central.apps ? krater && schemaOn.central.stagingOnlyApps == { };
    # skein maps each app in `apps` to secrets/central-prod-<app>.age
    # (hosts/skein/configuration.nix), so with the switch on it loads this file.
    "skein's krater password file exists" = builtins.pathExists ../secrets/central-prod-krater.age;
    "production units when on" =
      prod.systemd.units ? "krater-prod-web.service"
      && prod.systemd.units ? "krater-prod-worker.service"
      && prod.systemd.units ? "krater-prod-storage.service"
      && prod.systemd.units ? "krater-prod-build.service"
      && prod.systemd.units ? "krater-prod-network.service";
    "production vhosts when on" =
      pvhosts.krater-prod.serverName == "krater.patchworklabs.org"
      && pvhosts.krater-prod.locations."/".proxyPass == "http://krater-prod-web"
      && pvhosts.krater-prod-storage.serverName == "krater-storage.patchworklabs.org"
      && pvhosts.krater-prod-storage.locations."/".proxyPass == "http://127.0.0.1:3013";
    "production uses weave production" =
      prod.patchwork.services.krater-production.weave.issuer == "https://weave.patchworklabs.org";
    "production label prefix" =
      prod.patchwork.services.krater-production.compute.labelPrefix == "krater-prod-";
    "staging keeps weave staging" =
      prod.patchwork.services.krater.weave.issuer == "https://weave-staging.patchworklabs.org";
    "staging follows main" =
      on.patchwork.services.krater.follow.branch == "main"
      && units ? "krater-follow.timer"
      && !svc.krater-follow.restartIfChanged
      && !svc.krater-build.restartIfChanged
      && svc.krater-build.serviceConfig.IOSchedulingClass == "idle";
    "production follows its own branch" =
      prod.patchwork.services.krater-production.follow.branch == "production"
      && prod.patchwork.services.krater-production.follow.ancestorOf == "main"
      && prod.patchwork.services.krater-production.backup.beforeDeploy
      && !(units ? "krater-backup.service")
      && prod.systemd.units ? "krater-prod-follow.timer"
      && !pvc.krater-prod-follow.restartIfChanged
      && !pvc.krater-prod-build.restartIfChanged;
    "every lab host follows infra main" =
      lib.all (h: h.config.systemd.units ? "patchwork-upgrade.timer")
        [
          weft
          skein
          hem
        ];
    "CI deploy user for staging" =
      on.users.users ? krater-deploy && on.users.users.krater-deploy.openssh.authorizedKeys.keys != [ ];
    # Each key runs only the deploy command: no shell, no forwarding.
    "CI deploy keys are restricted to the deploy command" = lib.all (
      k:
      lib.hasPrefix "restrict,command=\"/nix/store/" k && lib.hasInfix "-krater-deploy\" ssh-ed25519 " k
    ) on.users.users.krater-deploy.openssh.authorizedKeys.keys;
    "CI deploy user has no extra groups" = on.users.users.krater-deploy.extraGroups == [ ];
    "CI deploy sudo is NOPASSWD only" = lib.all (
      r: lib.all (c: c.options == [ "NOPASSWD" ]) r.commands
    ) (lib.filter (r: r.users == [ "krater-deploy" ]) on.security.sudo.extraRules);
    "CI deploy user may only build and restart staging" =
      let
        rules = lib.filter (r: r.users == [ "krater-deploy" ]) on.security.sudo.extraRules;
        cmds = lib.concatMap (r: map (c: c.command) r.commands) rules;
      in
      lib.sort lib.lessThan cmds == [
        "/run/current-system/sw/bin/systemctl restart krater-web"
        "/run/current-system/sw/bin/systemctl start krater-build"
      ];
    "CI deploy user writes source-rev" =
      lib.elem "f /var/lib/krater/source-rev 0644 krater-deploy users -" on.systemd.tmpfiles.rules;
    "sshd on 2222 on the tailnet for CI" =
      lib.elem 2222 on.services.openssh.ports
      && lib.elem 2222 on.networking.firewall.interfaces.tailscale0.allowedTCPPorts;
    "no CI deploy user for production" =
      !(on.users.users ? krater-prod-deploy) && !(prod.users.users ? krater-prod-deploy);
    "krater is on hem" = hem.config.containers.central-staging.config.patchwork.centralDb.apps ? krater;
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
in
assert lib.assertMsg (failed == [ ]) "krater-weft: ${lib.concatStringsSep ", " failed}";
# The start scripts are build outputs, so check them at build time.
pkgs.runCommand "krater-weft" { } ''
  set -eu
  absent() {
    if grep -F -- "$1" "$2"; then
      echo "unexpected '$1' in $2" >&2
      exit 1
    fi
  }
  # lib.escapeShellArg leaves a name:address with no special characters
  # unquoted.
  hem="--add-host hem.wildebeest-stargazer.ts.net:100.67.124.123"
  skein="--add-host skein.wildebeest-stargazer.ts.net:100.109.223.51"

  # The portal, the worker, the database wait and the migrations get hem's
  # tailnet address. SeaweedFS does not talk to the database. On staging
  # (blue/green) one script does all four: settings, database wait,
  # migrations and the new slot.
  converge=${svc.krater-web.serviceConfig.ExecStart}
  test "$(grep -cF -- "$hem" "$converge")" = 4
  grep -F -- "$hem" ${svc.krater-worker.serviceConfig.ExecStart}
  grep -F 'from krater.config import get_settings; get_settings()' "$converge"
  grep -F 'alembic upgrade head' "$converge"
  grep -F 'The database is at a newer migration than this release' "$converge"
  # Both slots on loopback; nginx switches only after an HTTP 200, and the
  # old slot gets 30 s to finish its requests.
  grep -F 'echo 3010; else echo 3020;' "$converge"
  grep -F -- '--publish "127.0.0.1:$(port_of "$new"):8000"' "$converge"
  grep -F -- '--restart unless-stopped' "$converge"
  grep -F 'http://127.0.0.1:$(port_of "$1")/healthz' "$converge"
  grep -F 'systemctl try-reload-or-restart nginx.service' "$converge"
  grep -F 'docker stop --time 30 "krater-web-$old"' "$converge"
  # Each instance's Stash events secret goes into its own portal's env, and into nothing else of Krater's.
  stagingEvents=/run/agenix/stash-krater-events-staging
  prodEvents=/run/agenix/stash-krater-events
  portal_events() { # <converge script> <prefix> <its events file>
    webenv=$(grep -oE "/nix/store/[^ ]+-$2-web-env" "$1")
    test "$(grep -F stash-krater-events "$webenv")" = "grep -E '^KRATER_' $3"
    absent stash-krater-events "$1"
  }
  portal_events "$converge" krater "$stagingEvents"
  portal_events ${pvc.krater-prod-web.serviceConfig.ExecStart} krater-prod "$prodEvents"
  for f in ${
    lib.concatMapStringsSep " "
      (
        w:
        toString (
          lib.filter (lib.hasPrefix "/nix/store/") (lib.toList w.serviceConfig.ExecStartPre)
          ++ [ w.serviceConfig.ExecStart ]
        )
      )
      [
        svc.krater-worker
        pvc.krater-prod-worker
      ]
  }; do
    absent stash-krater-events "$f"
  done
  # The CI deploy command puts source-rev back when the release does not start or the worker does not come up.
  deploy=${lib.elemAt (lib.splitString "\"" (lib.head on.users.users.krater-deploy.openssh.authorizedKeys.keys)) 1}
  grep -F 'systemctl restart krater-web || notStarted' "$deploy"
  test "$(grep . "$deploy" | tail -1)" = notStarted
  # The same for real, against a fake systemd: production's follow, because it also dumps the database.
  PATH=${
    lib.makeBinPath [
      pkgs.jq
      pkgs.util-linux
    ]
  }:$PATH bash ${./krater-deploy.sh} "$deploy" ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  # Stash's web and worker get the secret and the plain settings of their own environment.
  stash_events() { # <start script> <main env file> <events file> <Krater host>
    grep -F -- "--env-file /run/agenix/$2 --env-file $3 " "$1"
    grep -F -- "--env 'EVENTS_CLIENTS=krater'" "$1"
    grep -F -- "--env 'EVENTS_KRATER_URL=https://$4/stash/events'" "$1"
  }
  for f in ${stashSvc.stash-staging-web.serviceConfig.ExecStart} ${stashSvc.stash-staging-worker.serviceConfig.ExecStart}; do
    stash_events "$f" stash-staging-env "$stagingEvents" krater-staging.patchworklabs.org
  done
  for f in ${stashSvc.stash-web.serviceConfig.ExecStart} ${stashSvc.stash-worker.serviceConfig.ExecStart}; do
    stash_events "$f" stash-env "$prodEvents" krater.patchworklabs.org
    absent staging "$f"
  done
  # The worker moves to a release only once that release is healthy, and before nginx sends it anyone.
  grep -F 'systemctl --no-block try-restart krater-worker.service' "$converge"
  order=$(grep -nE '^ *(if \[ -z "\$ok" \]; then|move_worker|serve "\$new")$' "$converge" | tail -3 | sed 's/^[0-9]*: *//')
  test "$order" = "$(printf '%s\n' 'if [ -z "$ok" ]; then' move_worker 'serve "$new"')"
  grep -F -- '--time 120 krater-worker' ${pkgs.writeText "worker-stop" svc.krater-worker.serviceConfig.ExecStop}
  # The worker reads KRATER_EDGE_PING_EXPECTED. Both workers get it.
  # lib.escapeShellArg quotes the pair, because of the "=".
  grep -F -- "--env 'KRATER_EDGE_PING_EXPECTED=true'" ${svc.krater-worker.serviceConfig.ExecStart}
  grep -F -- "--env 'KRATER_EDGE_PING_EXPECTED=true'" ${pvc.krater-prod-worker.serviceConfig.ExecStart}
  # Partner compute: the settings check, the database wait, the migrations, the new slot and the worker mount the
  # sites file, and its content is part of what decides if the serving slot is replaced.
  pmount="--mount type=bind,source=${partnerSites},target=/run/secrets/partner-sites.json,readonly"
  tr -d "'" < ${partner.krater-web.serviceConfig.ExecStart} > partner-web
  tr -d "'" < ${partner.krater-worker.serviceConfig.ExecStart} > partner-worker
  test "$(grep -F -- "$pmount" partner-web | grep -vcF sha256sum)" = 4
  grep -F 'cat ${partnerSites}; } | sha256sum' partner-web
  grep -F -- "$pmount" partner-worker
  # A sites file with an error stops the script before the new slot, the worker and the old slot.
  order=$(grep -nE '^ *(load\(get_settings\(\)\.partner_sites_file\)|docker run --detach .*|move_worker|serve "\$new"|docker stop .*)$' partner-web | tail -5 | sed 's/^[0-9]*: *//; s/ .*//')
  test "$order" = "$(printf '%s\n' 'load(get_settings().partner_sites_file)' docker move_worker serve docker)"
  for f in partner-web partner-worker; do
    grep -F -- '--env KRATER_COMPUTE_PROVIDERS=vast,lambda,azure,partner ' "$f"
    grep -F -- '--env KRATER_PARTNER_SITES_FILE=/run/secrets/partner-sites.json ' "$f"
    grep -F -- '--env KRATER_COMPUTE_MODE=off ' "$f"
    grep -F -- '--env KRATER_COMPUTE_DEFINITION_FILES=true ' "$f"
  done
  # Azure: staging rents in its own resource group. Only the worker gets the login file; the portal's containers
  # get the settings, never the file.
  amount="--mount type=bind,source=/run/krater/azure-credentials.json,target=/run/secrets/azure-credentials.json,readonly"
  grep -F -- "$amount" partner-worker
  absent "target=/run/secrets/azure-credentials.json" partner-web
  for f in partner-web partner-worker; do
    grep -F -- '--env KRATER_AZURE_MODE=live ' "$f"
    grep -F -- '--env KRATER_AZURE_RESOURCE_GROUP=rg-ganymede-sandbox ' "$f"
    grep -F -- '--env KRATER_COMPUTE_DEFINITION_BUILDER=azure ' "$f"
  done
  ${lib.optionalString (!hasProdPartnerSites) ''
    for f in ${pvc.krater-prod-web.serviceConfig.ExecStart} ${pvc.krater-prod-worker.serviceConfig.ExecStart}; do
      absent partner "$f"
      absent DEFINITION_FILES "$f"
    done
  ''}
  # Production with it: its own file, and none of staging's settings.
  tr -d "'" < ${prodPartner.krater-prod-web.serviceConfig.ExecStart} > prod-partner-web
  tr -d "'" < ${prodPartner.krater-prod-worker.serviceConfig.ExecStart} > prod-partner-worker
  for f in prod-partner-web prod-partner-worker; do
    grep -F -- "--mount type=bind,source=${prodPartnerSites},target=/run/secrets/partner-sites.json,readonly" "$f"
    grep -F -- '--env KRATER_COMPUTE_PROVIDERS=vast,azure,partner ' "$f"
    grep -F -- '--env KRATER_COMPUTE_MODE=off ' "$f"
    grep -F -- '--env KRATER_COMPUTE_DEFINITION_FILES=true ' "$f"
    absent /run/krater/ "$f"
    # The folder of the sites' busy times, and where Krater finds it.
    grep -F -- '--mount type=bind,source=/var/lib/krater-partner-busy,target=/run/partner-busy,readonly' "$f"
    grep -F -- '--env KRATER_PARTNER_BUSY_DIR=/run/partner-busy ' "$f"
    # Azure: production rents in its own resource group, never staging's.
    grep -F -- '--env KRATER_AZURE_MODE=live ' "$f"
    grep -F -- '--env KRATER_AZURE_RESOURCE_GROUP=rg-ganymede-prod ' "$f"
    grep -F -- '--env KRATER_COMPUTE_DEFINITION_BUILDER=azure ' "$f"
    absent rg-ganymede-sandbox "$f"
    # Its own reserve, never staging's.
    grep -F -- '--env KRATER_COMPUTE_IMAGE_RESERVE_PERCENT=30 ' "$f"
    absent IMAGE_RESERVE_PERCENT=70 "$f"
  done
  # Production's own Azure login, in the worker alone.
  grep -F -- '--mount type=bind,source=/run/krater-prod/azure-credentials.json,target=/run/secrets/azure-credentials.json,readonly' prod-partner-worker
  absent "target=/run/secrets/azure-credentials.json" prod-partner-web
  # A release reads the busy times before it starts. Staging has none.
  grep -F 'from krater.partner.busy_file import busy' prod-partner-web
  absent partner-busy partner-web
  absent partner-busy partner-worker
  # Production's script does the same with its own names, ports, state and database host.
  pconverge=${pvc.krater-prod-web.serviceConfig.ExecStart}
  test "$(grep -cF -- "$skein" "$pconverge")" = 4
  grep -F -- "$skein" ${pvc.krater-prod-worker.serviceConfig.ExecStart}
  grep -F 'from krater.config import get_settings; get_settings()' "$pconverge"
  grep -F 'alembic upgrade head' "$pconverge"
  grep -F 'echo 3012; else echo 3022;' "$pconverge"
  grep -F 'docker stop --time 30 "krater-prod-web-$old"' "$pconverge"
  grep -F 'systemctl --no-block try-restart krater-prod-worker.service' "$pconverge"
  grep -F '/var/lib/krater-prod/nginx-upstream.conf' "$pconverge"
  grep -F '/var/lib/krater-prod/active-slot' "$pconverge"
  # Neither script touches the other site's containers, worker or files.
  if grep -E '"krater-web-|krater-worker\.service|/var/lib/krater/|/run/krater/|--network krater ' "$pconverge"; then exit 1; fi
  absent 'krater-prod' "$converge"
  absent "--add-host" ${svc.krater-storage.serviceConfig.ExecStart}

  grep -F -- '--env VOLUME_MAX=150 ' ${svc.krater-storage.serviceConfig.ExecStart}
  grep -F -- '--env VOLUME_MAX=250 ' ${pvc.krater-prod-storage.serviceConfig.ExecStart}
  grep -F 'docker builder prune -f --filter until=168h' ${svc.krater-build.serviceConfig.ExecStart}

  # Loopback only: nginx is the way in.
  grep -F -- '--publish 127.0.0.1:3011:8333' ${svc.krater-storage.serviceConfig.ExecStart}

  # alastor routes both names to weft over the tailnet.
  grep -F 'Host(`krater-staging.patchworklabs.org`)' ${edgeToml}
  grep -F 'Host(`krater-staging-storage.patchworklabs.org`)' ${edgeToml}
  # With the switch off, alastor has no production routes.
  absent 'Host(`krater.patchworklabs.org`)' ${edgeOffToml}
  absent 'Host(`krater-storage.patchworklabs.org`)' ${edgeOffToml}
  grep -F 'Host(`krater-staging.patchworklabs.org`)' ${edgeOffToml}

  # Production: its own network, image repository, state and ports, and skein.
  absent "hem.wildebeest-stargazer.ts.net" ${pvc.krater-prod-web.serviceConfig.ExecStart}
  grep -F -- '--network krater-prod ' ${pvc.krater-prod-web.serviceConfig.ExecStart}
  grep -F -- '--publish 127.0.0.1:3013:8333' ${pvc.krater-prod-storage.serviceConfig.ExecStart}
  grep -F -- '/var/lib/krater-prod/storage:/data' ${pvc.krater-prod-storage.serviceConfig.ExecStart}
  grep -F 'docker image ls krater-prod ' ${pvc.krater-prod-build.serviceConfig.ExecStart}
  # With the switch on, alastor routes production's two names to weft too.
  grep -F 'Host(`krater.patchworklabs.org`)' ${edgeProdToml}
  grep -F 'Host(`krater-storage.patchworklabs.org`)' ${edgeProdToml}
  grep -F 'Host(`krater-staging.patchworklabs.org`)' ${edgeProdToml}

  # Staging's build cleans only its own repository, so it never removes a
  # production image.
  grep -F 'docker image ls krater ' ${svc.krater-build.serviceConfig.ExecStart}

  # The follow timer gates on Krater's checks, and puts the old commit back
  # when a build fails.
  grep -F 'api.github.com/repos/patchworklabsorg/krater/commits/' ${svc.krater-follow.serviceConfig.ExecStart}
  grep -F 'refs/heads/main' ${svc.krater-follow.serviceConfig.ExecStart}
  # The merge queue's green checks alone do not deploy a commit that has no image yet.
  grep -F '.name == "image" and .conclusion == "success"' ${svc.krater-follow.serviceConfig.ExecStart}
  grep -F 'echo "$current" > /var/lib/krater/source-rev' ${svc.krater-follow.serviceConfig.ExecStart}
  # An empty source-rev (the `rev` fallback) stays empty, not one newline.
  grep -F ': > /var/lib/krater/source-rev' ${svc.krater-follow.serviceConfig.ExecStart}
  # Production follows its own branch, into its own state directory.
  grep -F 'refs/heads/production' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  grep -F '/var/lib/krater-prod/source-rev' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  absent 'refs/heads/main' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  absent '/var/lib/krater/source-rev' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  # Only a commit on main deploys to production, and only once it answers.
  grep -F 'compare/main...$remote' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  # Its follow asks the slot that serves.
  grep -F 'port=3022; else port=3012;' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  grep -F 'http://127.0.0.1:$port/healthz/worker' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  # Staging's follow asks the slot that serves.
  grep -F 'port=3020; else port=3010;' ${svc.krater-follow.serviceConfig.ExecStart}
  grep -F 'http://127.0.0.1:$port/healthz/worker' ${svc.krater-follow.serviceConfig.ExecStart}
  absent 'compare/' ${svc.krater-follow.serviceConfig.ExecStart}
  # Production dumps its schema before a deploy, from skein by address.
  grep -F 'systemctl start krater-prod-backup' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  grep -F '/var/lib/krater-prod/skip-backup' ${pvc.krater-prod-follow.serviceConfig.ExecStart}
  # The password never reaches pg_dump's command line.
  grep -F 'PGPASSFILE' ${pvc.krater-prod-backup.serviceConfig.ExecStart}
  # An older release starts on a database a newer one migrated.
  grep -F 'The database is at a newer migration than this release' "$pconverge"
  absent '"$url"' ${pvc.krater-prod-backup.serviceConfig.ExecStart}
  grep -F -- '--schema=krater' ${pvc.krater-prod-backup.serviceConfig.ExecStart}
  grep -F 'PGHOSTADDR=100.109.223.51' ${pvc.krater-prod-backup.serviceConfig.ExecStart}
  grep -F '/var/lib/krater-prod/backups' ${pvc.krater-prod-backup.serviceConfig.ExecStart}
  absent 'krater-backup' ${svc.krater-follow.serviceConfig.ExecStart}
  # Both pull CI's image of the commit first, check its label, and build from source only without it.
  grep -F 'docker pull ghcr.io/patchworklabsorg/krater:"$rev"' ${svc.krater-build.serviceConfig.ExecStart}
  grep -F 'docker pull ghcr.io/patchworklabsorg/krater:"$rev"' ${pvc.krater-prod-build.serviceConfig.ExecStart}
  grep -F 'org.patchworklabs.krater.rev' ${pvc.krater-prod-build.serviceConfig.ExecStart}
  # Staging and production build one image at a time.
  grep -F 'flock /run/krater-docker-build.lock docker build' ${svc.krater-build.serviceConfig.ExecStart}
  grep -F 'flock /run/krater-docker-build.lock docker build' ${pvc.krater-prod-build.serviceConfig.ExecStart}
  grep -F 'http://weft.wildebeest-stargazer.ts.net' ${edgeToml}

  # A container that its unit is attached to logs once, through the unit.
  for f in ${svc.krater-storage.serviceConfig.ExecStart} ${svc.krater-worker.serviceConfig.ExecStart} \
    ${pvc.krater-prod-storage.serviceConfig.ExecStart} ${pvc.krater-prod-worker.serviceConfig.ExecStart}; do
    grep -F -- '--log-driver none' "$f"
  done
  # The portal runs detached, so only Docker can log it.
  grep -F -- '--log-driver journald' "$converge"

  # The shell gateway: its unit logs it, it listens on loopback, and it asks the portal through nginx. It gets
  # its own two variables and none of Krater's settings or secrets.
  gw=${svc.krater-gateway.serviceConfig.ExecStart}
  grep -F -- '--log-driver none' "$gw"
  grep -F -- '--restart no' "$gw"
  grep -F -- '--network host' "$gw"
  grep -F -- '--add-host krater-staging.patchworklabs.org:127.0.0.1' "$gw"
  grep -F 'KRATER_GATEWAY_PORTAL_URL=http://krater-staging.patchworklabs.org ' "$gw"
  grep -F 'KRATER_GATEWAY_LISTEN=127.0.0.1:3014 ' "$gw"
  grep -F '"$(cat /run/krater/image)"' "$gw"
  grep -F '/app/gateway/dist/krater-gateway' "$gw"
  absent '--env-file' "$gw"
  absent "$hem" "$gw"
  absent KRATER_DATABASE "$gw"
  # A new release restarts it once, after it serves; the release that already serves leaves it be.
  test "$(grep -cF 'try-restart krater-gateway.service' "$converge")" = 1
  test "$(grep -nF 'try-restart krater-gateway.service' "$converge" | cut -d: -f1)" -gt \
    "$(grep -nF 'serves from the $new slot' "$converge" | cut -d: -f1)"
  # Production's converge is as it was without the gateway, and its own gateway restarts its own unit.
  absent gateway "$pconverge"
  grep -F 'try-restart krater-prod-gateway.service' ${prodGateway.systemd.services.krater-prod-web.serviceConfig.ExecStart}
  grep -F 'KRATER_GATEWAY_LISTEN=127.0.0.1:3015 ' ${prodGateway.systemd.services.krater-prod-gateway.serviceConfig.ExecStart}

  # The CI deploy command takes one full SHA and nothing else, and puts the
  # old SHA back when the build fails.
  # lib.match drops string context, so name the key itself here too: that
  # puts the deploy script in the sandbox.
  : ${lib.escapeShellArg (lib.head on.users.users.krater-deploy.openssh.authorizedKeys.keys)}
  deploy=${lib.head (lib.match ''restrict,command="([^"]+)".*'' (lib.head on.users.users.krater-deploy.openssh.authorizedKeys.keys))}
  grep -F '^[0-9a-f]{40}$' "$deploy"
  grep -F '> /var/lib/krater/source-rev' "$deploy"
  grep -F 'sudo /run/current-system/sw/bin/systemctl start krater-build' "$deploy"
  grep -F 'sudo /run/current-system/sw/bin/systemctl restart krater-web' "$deploy"
  grep -F 'echo "$old" > /var/lib/krater/source-rev' "$deploy"
  absent 'krater-prod' "$deploy"
  touch $out
''
