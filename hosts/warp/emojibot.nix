# Emojibot on warp for #emojibot in the Patchwork Slack: the instance settings
# and the secret. Setup: README.md, "Emojibot on warp".
#
# The secret is declared only when its .age file exists, so warp builds before
# it is written. Until then the bot does not start.
{ config, lib, ... }:
let
  envFile = ../../secrets/emojibot-env.age;
  hasEnv = builtins.pathExists envFile;
in
{
  imports = [ ../../modules/emojibot ];

  age.secrets = lib.optionalAttrs hasEnv {
    emojibot-env = {
      file = envFile;
      mode = "400";
    };
  };

  # The secret's path never changes, so restart on the hash of the file.
  systemd.services.emojibot.restartTriggers = lib.optional hasEnv (
    builtins.hashFile "sha256" envFile
  );

  patchwork.services.emojibot = {
    enable = true;
    # Also in the routes of ../alastor/edge.nix.
    domain = "emojibot.patchworklabs.org";
    port = 3011;
    workspace = "patchworklabs";
    teamId = "T07986PHP2R";
    channel = "C078WHPFMJT"; # #emojibot
    admins = [
      "U079DHX7FB6" # jsp
      "U079PPPT189" # krn
    ];
    environmentFile = "${config.age.secretsDir}/emojibot-env";
  };
}
