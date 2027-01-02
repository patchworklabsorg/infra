# Emojibot: a member posts an image in the Slack channel with a name, and the
# bot adds it as a custom emoji. One process, no database, no Docker.
#
# The bot has two identities:
#   - its Slack app (bot token, signing secret) reads the channel and replies;
#   - a browser session of a normal Slack user (xoxc token and cookie) calls
#     emoji.add and emoji.remove, because Slack has no API for them outside
#     Enterprise. The session can do all that its user can do, so use a service
#     account that is a plain member. Slack then also limits emoji.remove to
#     the emoji that this account added. The bot itself does not check who
#     added an emoji: any member of the channel can delete any emoji that the
#     bot added, because the text of their own message gives the name.
#
# environmentFile must contain:
#   SLACK_SIGNING_SECRET=...   SLACK_BOT_TOKEN=xoxb-...      (the Slack app)
#   SLACK_BOT_USER_TOKEN=xoxc-...   SLACK_COOKIE="d=xoxd-..."  (the service account)
# "remove bg" is off: the bot uploads the original image and says so. To turn it
# on, set BACKGROUND_REMOVAL_URL in that file to a server that takes an image by
# POST and returns a PNG.
# Do not set SLACK_APP_TOKEN: the library then uses Socket Mode and does not
# check request signatures.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.patchwork.services.emojibot;
in
{
  options.patchwork.services.emojibot = {
    enable = lib.mkEnableOption "Emojibot";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix { }";
      description = "The emojibot package.";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      description = "Public host name. nginx passes only /slack on it.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      description = "Port of the bot on this host. Not opened in the firewall.";
    };

    workspace = lib.mkOption {
      type = lib.types.str;
      description = "Slack workspace name: <workspace>.slack.com.";
    };

    teamId = lib.mkOption {
      type = lib.types.str;
      description = "Slack team ID (T...). Deletes need it.";
    };

    channel = lib.mkOption {
      type = lib.types.str;
      description = "ID of the channel the bot works in.";
    };

    admins = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      description = "Slack user IDs that may use the buttons and shortcuts on the messages of others. Slack workspace admins always can.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.str;
      description = "Env file with the secrets, as a path on the host. The bot does not start while it does not exist.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.emojibot = {
      description = "Emojibot for ${cfg.workspace}.slack.com";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      unitConfig.ConditionPathExists = cfg.environmentFile;
      environment = {
        NODE_ENV = "production";
        PORT = toString cfg.port;
        SLACK_WORKSPACE = cfg.workspace;
        SLACK_TEAM_ID = cfg.teamId;
        SLACK_CHANNEL = cfg.channel;
        ADMINS = lib.concatStringsSep "," cfg.admins;
        HOME = "/run/emojibot";
        # A closed port. With no URL, the bot sends the image to Hack Club's
        # Replicate proxy, even without a token for it.
        BACKGROUND_REMOVAL_URL = "http://127.0.0.1:9/";
      };
      serviceConfig = {
        ExecStart = lib.getExe cfg.package;
        EnvironmentFile = cfg.environmentFile;
        # See the header: it turns the signature check off.
        UnsetEnvironment = "SLACK_APP_TOKEN";
        Restart = "always";
        RestartSec = 10;

        # It writes each image to ./tmp for the time of one upload.
        RuntimeDirectory = "emojibot";
        WorkingDirectory = "/run/emojibot";

        # bun compiles at run time, so no MemoryDenyWriteExecute.
        DynamicUser = true;
        MemoryMax = "512M";
        CapabilityBoundingSet = "";
        LockPersonality = true;
        PrivateDevices = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
        UMask = "0077";
      };
    };

    # Only Slack's endpoint. /health calls Slack on each request, so it stays
    # on the host: curl 127.0.0.1:<port>/health.
    services.nginx.virtualHosts.emojibot = {
      serverName = cfg.domain;
      listen = [
        {
          addr = "0.0.0.0";
          port = 80;
        }
      ];
      locations."= /slack".proxyPass = "http://127.0.0.1:${toString cfg.port}";
      locations."/".return = "404";
    };
  };
}
