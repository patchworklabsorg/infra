# Checks what keeps the apps up after a bad boot (issues 140 and 141):
#   - the Stash, Quilt and Selvage units want Docker and do not require it, so
#     a failed first start of Docker does not cancel them;
#   - their workers do not pull an image, so a worker that restarts alone stays
#     on the build of its web server;
#   - the lab hosts give up on a DNS server that does not answer after 1
#     second, except weft, whose containers would lose DNS.
# Evaluation only.
#   nix build .#checks.<system>.boot-resilience
{ pkgs, hosts }:
let
  inherit (pkgs) lib;
  apps = {
    hank = "stash";
    batting = "quilt";
    twill = "selvage";
  };
  units = lib.concatLists (
    lib.mapAttrsToList (
      host: app:
      map
        (suffix: {
          name = "${host}:${app}${suffix}";
          unit = hosts.${host}.config.systemd.services."${app}${suffix}";
        })
        [
          "-web"
          "-worker"
          "-staging-web"
          "-staging-worker"
        ]
    ) apps
  );
  docker = "docker.service";
  badUnits = map (u: u.name) (
    lib.filter (
      { unit, ... }:
      !(
        lib.elem docker unit.wants
        && lib.elem docker unit.after
        && lib.elem docker unit.partOf
        && !(lib.elem docker unit.requires)
        && !(lib.elem docker unit.bindsTo)
        && unit.serviceConfig.Restart == "always"
      )
    ) units
  );
  pullingWorkers = map (u: u.name) (
    lib.filter (
      { name, unit }:
      lib.hasSuffix "-worker" name
      && lib.any (lib.hasSuffix "-pull") (map toString unit.serviceConfig.ExecStartPre)
    ) units
  );
  dnsOptions = host: hosts.${host}.config.networking.resolvconf.extraOptions;
  labHosts = lib.attrNames (
    lib.filterAttrs (_: h: h.config ? patchwork && h.config.patchwork ? lanNameservers) hosts
  );
  badDns = lib.filter (host: (lib.elem "timeout:1" (dnsOptions host)) != (host != "weft")) labHosts;
in
assert lib.assertMsg (lib.elem "weft" labHosts) "boot-resilience: weft is not a lab host";
assert lib.assertMsg (
  badUnits == [ ]
) "boot-resilience: units that a failed Docker start can leave down: ${toString badUnits}";
assert lib.assertMsg (
  pullingWorkers == [ ]
) "boot-resilience: workers that pull an image: ${toString pullingWorkers}";
assert lib.assertMsg (badDns == [ ]) "boot-resilience: wrong DNS timeout on: ${toString badDns}";
pkgs.runCommand "boot-resilience" { } ''
  echo "checked ${toString (lib.length units)} units and DNS on: ${toString labHosts}"
  touch $out
''
