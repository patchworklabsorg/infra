# Reads when partner compute's machines aren't free, for Krater on weft
# (../weft/partner-busy.nix takes the files from here). A timer runs a private
# script that reads the partner's own calendar and writes one file of busy
# times for each site, in `dir`.
#
# It runs here and not on weft because people who administer only Krater have
# root on weft, and the calendar's login is not theirs to use. weft gets the
# files: times only, no login and no names.
#
# This repo is public: the script, its config and its login are agenix secrets,
# and nothing here says where the times come from:
#   krater-partner-busy-script.age   Python, standard library only
#   krater-partner-busy-config.age   its JSON config; login_file there must be
#                                    /run/credentials/krater-partner-busy.service/login
#                                    and out_dir the `dir` below
#   krater-partner-busy-login.age    the calendar's login
# Logs: journalctl -u krater-partner-busy
{
  config,
  lib,
  pkgs,
  ...
}:
let
  dir = "/var/lib/krater-partner-busy";
  user = "krater-partner-busy";
  # weft, and the port that only it may use. On the lab network, not the
  # tailnet: no grant there has a lab host reach another one's web server.
  reader = "10.90.3.61";
  port = 8090;
  secrets = [
    "script"
    "config"
    "login"
  ];
in
{
  age.secrets = lib.genAttrs (map (n: "krater-partner-busy-${n}") secrets) (name: {
    file = ../../secrets + "/${name}.age";
    mode = "400";
  });

  users.users.${user} = {
    isSystemUser = true;
    group = user;
  };
  users.groups.${user} = { };
  # nginx reads the files as another user.
  systemd.tmpfiles.rules = [ "d ${dir} 0755 ${user} ${user} -" ];

  systemd.services.krater-partner-busy = {
    description = "Write when partner compute's machines aren't free";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = user;
      Group = user;
      LoadCredential = map (n: "${n}:${config.age.secrets."krater-partner-busy-${n}".path}") secrets;
      ReadWritePaths = [ dir ];
      TimeoutStartSec = "5min";
      # -I: no module from the working directory or the environment.
      ExecStart = "${pkgs.python3}/bin/python3 -I %d/script %d/config";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      NoNewPrivileges = true;
      CapabilityBoundingSet = "";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
    };
  };
  systemd.timers.krater-partner-busy = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:0/30";
      RandomizedDelaySec = "2min";
      Persistent = true;
    };
  };

  # The files, and a list of them in JSON, for weft only.
  services.nginx.virtualHosts.krater-partner-busy = {
    listen = [
      {
        addr = "0.0.0.0";
        inherit port;
      }
    ];
    locations."/" = {
      root = dir;
      extraConfig = ''
        # The address that connected: real_ip_header lets a tailnet peer name
        # another one (./configuration.nix).
        if ($realip_remote_addr != ${reader}) { return 403; }
        allow ${reader};
        deny all;
        autoindex on;
        autoindex_format json;
      '';
    };
  };
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -p tcp -s ${reader} --dport ${toString port} -j nixos-fw-accept
  '';
}
