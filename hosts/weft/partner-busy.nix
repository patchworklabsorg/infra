# When partner compute's machines aren't free: a timer takes the files of busy
# times from warp and puts them in `dir`. Krater production reads that folder
# (Krater's docs/compute/partner.md, "A busy source from a file").
#
# ../warp/partner-busy.nix makes the files, and says why that is not done here.
#
# To use them: see a file in `dir`, and only then name
# `krater.partner.busy_file:busy` in the sites file, once Krater's `production`
# branch has that module. From then on a release without a good file doesn't
# start. To turn this off, go the other way: first take the busy source out of
# the sites file and deploy that, then remove this.
#
# secrets/krater-partner-busy-alert.age is optional: a Slack incoming-webhook
# URL alone on one line, for the alert when the files get old.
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
  source = "http://10.90.3.56:8090"; # warp, on the lab network
  alertSecret = ../../secrets/krater-partner-busy-alert.age;
  alert = builtins.pathExists alertSecret;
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
  # How old a file may get before admins hear of it: three missed runs on warp.
  # Krater closes the site when it is 24 hours old.
  alertMinutes = 120;
in
{
  age.secrets = lib.optionalAttrs alert {
    krater-partner-busy-alert = {
      file = alertSecret;
      mode = "400";
    };
  };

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
    description = "Take the partner's busy times from warp";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    path = [
      pkgs.curl
      pkgs.jq
    ];
    serviceConfig = hardening // {
      ReadWritePaths = [ dir ];
      TimeoutStartSec = "3min";
    };
    # Each file is replaced in one step, and only by a complete one, so the last
    # good file stays when anything fails. It keeps the time warp wrote it, which
    # the alert below goes by.
    script = ''
      set -o pipefail
      get() { curl -fsS --max-time 20 --retry 2 "$@"; }
      names=$(get ${source}/ | jq -r '.[].name | select(test("^PTN-[0-9]{4}\\.json$"))')
      if [ -z "$names" ]; then
        echo "warp has no file of busy times" >&2
        exit 1
      fi
      new=$(mktemp -p ${dir} .new-XXXXXX)
      trap 'rm -f "$new"' EXIT
      failed=0
      for name in $names; do
        if get -R -o "$new" "${source}/$name" \
          && jq -e '(.fetched_at | type == "string") and (.until | type == "string") and (.busy | type == "array")' "$new" > /dev/null \
          && chmod 0644 "$new" \
          && mv "$new" "${dir}/$name"; then
          echo "took $name"
        else
          echo "did not take $name" >&2
          failed=1
        fi
      done
      exit "$failed"
    '';
  };
  # After each run on warp, which starts at :00 and :30 and up to 2 minutes later.
  systemd.timers.krater-partner-busy = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:5/10";
      Persistent = true;
    };
  };

  systemd.services.krater-partner-busy-alert = lib.mkIf alert {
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
    # file together: remove the file of a site that ended, on warp first and then
    # here. With a second site, a file that was never written goes unnoticed while
    # the other is good.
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
        say ":rotating_light: Krater: $problem New bookings don't reach Krater, and the site closes when the file is 24 hours old. See journalctl -u krater-partner-busy on warp, then on weft."
        touch "$told"
      fi
    '';
  };
  systemd.timers.krater-partner-busy-alert = lib.mkIf alert {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # Not before the first runs have brought a file, at most 37 minutes away.
      OnActiveSec = "45min";
      OnUnitActiveSec = "15min";
    };
  };
}
