# When partner compute's machines aren't free: a timer runs a private script
# that reads the partner's own calendar and writes one file of busy times for
# each site, in `dir`. Krater production reads that folder (Krater's
# docs/compute/partner.md, "A busy source from a file").
#
# This repo is public: the script, its config and its login are agenix secrets,
# and nothing here says where the times come from. The script's own copy is
# private too. All of this is off until the three secrets exist:
#   krater-partner-busy-script.age   Python, standard library only
#   krater-partner-busy-config.age   its JSON config; login_file there must be
#                                    /run/credentials/krater-partner-busy.service/login
#                                    and out_dir the `dir` below
#   krater-partner-busy-login.age    the calendar's login
# A fourth is optional: krater-partner-busy-alert.age, a Slack incoming-webhook
# URL alone on one line, for the alert when the files get old.
#
# Order: merge this with the secrets, see a file in `dir`, and only then name
# `krater.partner.busy_file:busy` in the sites file, once Krater's `production`
# branch has that module. From then on a release without a good file doesn't
# start. To turn this off, go the other way: first take the busy source out of
# the sites file and deploy that, then remove the secrets.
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
  secret = name: ../../secrets + "/krater-partner-busy-${name}.age";
  has = name: builtins.pathExists (secret name);
  enable = has "script" && has "config" && has "login";
  hardening = {
    Type = "oneshot";
    User = user;
    Group = user;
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
  # How old a file may get before admins hear of it: three missed runs. Krater
  # closes the site when it is 24 hours old.
  alertMinutes = 120;
in
{
  config = lib.mkIf enable {
    age.secrets =
      lib.genAttrs
        (map (n: "krater-partner-busy-${n}") (
          [
            "script"
            "config"
            "login"
          ]
          ++ lib.optional (has "alert") "alert"
        ))
        (name: {
          file = ../../secrets + "/${name}.age";
          mode = "400";
        });

    users.users.${user} = {
      isSystemUser = true;
      group = user;
    };
    users.groups.${user} = { };

    # Before Docker starts Krater's containers, which mount it. They read it as
    # another user.
    systemd.tmpfiles.rules = [ "d ${dir} 0755 ${user} ${user} -" ];

    patchwork.services.krater-production.compute.partnerBusyDir = lib.mkIf (
      config.patchwork.services.krater-production.compute.partnerSitesFile != null
    ) dir;

    systemd.services.krater-partner-busy = {
      description = "Write when partner compute's machines aren't free";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = hardening // {
        LoadCredential = map (n: "${n}:${config.age.secrets."krater-partner-busy-${n}".path}") [
          "script"
          "config"
          "login"
        ];
        ReadWritePaths = [ dir ];
        TimeoutStartSec = "5min";
        # -I: no module from the working directory or the environment.
        ExecStart = "${pkgs.python3}/bin/python3 -I %d/script %d/config";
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

    systemd.services.krater-partner-busy-alert = lib.mkIf (has "alert") {
      description = "Tell admins when the partner's busy times are out of date";
      path = [
        pkgs.curl
        pkgs.findutils
      ];
      serviceConfig = hardening // {
        LoadCredential = [ "webhook:${config.age.secrets.krater-partner-busy-alert.path}" ];
        StateDirectory = "krater-partner-busy-alert";
      };
      # Once when it starts, once a day while it lasts, and once when it ends.
      # A failed post is tried again on the next run. It looks at every site's
      # file together: remove the file of a site that ended, and with a second
      # site, a file that was never written goes unnoticed while the other is good.
      script = ''
        told="$STATE_DIRECTORY/told"
        say() {
          # The URL on stdin: an argument would show in the process list.
          printf 'url = "%s"\n' "$(head -n1 "$CREDENTIALS_DIRECTORY/webhook")" \
            | curl -fsS -o /dev/null --max-time 20 -H 'Content-Type: application/json' \
                --data "{\"text\": \"$1\"}" --config -
        }
        if [ -z "$(find ${dir} -maxdepth 1 -name 'PTN-*.json')" ]; then
          problem="There is no file of a partner's busy times."
        elif [ -n "$(find ${dir} -maxdepth 1 -name 'PTN-*.json' -mmin +${toString alertMinutes})" ]; then
          problem="A partner's busy times are more than ${toString (alertMinutes / 60)} hours old."
        else
          if [ -e "$told" ]; then
            say ":white_check_mark: Krater: The partner's busy times are up to date again."
            rm "$told"
          fi
          exit 0
        fi
        if [ -z "$(find "$told" -mmin -1435 2>/dev/null)" ]; then
          say ":rotating_light: Krater: $problem New bookings don't reach Krater, and the site closes when the file is 24 hours old. See journalctl -u krater-partner-busy on weft."
          touch "$told"
        fi
      '';
    };
    systemd.timers.krater-partner-busy-alert = lib.mkIf (has "alert") {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # Not before the first run has written its file, at most 32 minutes away.
        OnActiveSec = "45min";
        OnUnitActiveSec = "15min";
      };
    };
  };
}
