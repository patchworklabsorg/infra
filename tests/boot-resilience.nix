# Checks what keeps the apps up after a bad boot (issues 140 and 141):
#   - the Stash, Quilt, Selvage and Krater units want Docker and do not require
#     it, so a failed first start of Docker does not cancel them. The same holds
#     for each other: no unit of an app requires another one. (Weave is not on a
#     lab host: tests/weave-alastor.nix checks it.)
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
  kraterUnits =
    lib.concatMap
      (
        prefix:
        map
          (suffix: {
            name = "weft:${prefix}${suffix}";
            unit = hosts.weft.config.systemd.services."${prefix}${suffix}";
          })
          [
            "-network"
            "-storage"
            "-web"
            "-worker"
          ]
      )
      [
        "krater"
        "krater-prod"
      ];
  # krater-build has no Restart (a deploy must see it fail): krater-web starts it on each retry.
  badBuilds = lib.filter (name: hosts.weft.config.systemd.services.${name}.requires != [ ]) [
    "krater-build"
    "krater-prod-build"
  ];
  survivesDockerFailure = import ./survives-docker-failure.nix { inherit lib; };
  badUnits = map (u: u.name) (lib.filter (u: !(survivesDockerFailure u.unit)) (units ++ kraterUnits));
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
assert lib.assertMsg (badUnits ++ badBuilds == [ ])
  "boot-resilience: units that a failed Docker start can leave down: ${
    toString (badUnits ++ badBuilds)
  }";
assert lib.assertMsg (
  pullingWorkers == [ ]
) "boot-resilience: workers that pull an image: ${toString pullingWorkers}";
assert lib.assertMsg (badDns == [ ]) "boot-resilience: wrong DNS timeout on: ${toString badDns}";
pkgs.runCommand "boot-resilience" { } ''
  echo "checked ${
    toString (lib.length (units ++ kraterUnits))
  } units and DNS on: ${toString labHosts}"
  touch $out
''
