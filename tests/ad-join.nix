# Checks that sssd restarts by itself, every 30s with no start limit, on
# every host that joins patchwork.internal. When sssd stays failed, sshd
# closes every login, local accounts and CI deploy keys too (see
# modules/ad-join). Evaluation only.
#   nix build .#checks.<system>.ad-join
{
  pkgs,
  hosts,
}:
let
  inherit (pkgs) lib;
  joined = lib.filterAttrs (
    _: h: h.config ? patchwork && h.config.patchwork ? ad && h.config.patchwork.ad.enable
  ) hosts;
  bad = lib.attrNames (
    lib.filterAttrs (
      _: h:
      let
        # The unit file as systemd reads it, so a second definition of a key
        # (from nixpkgs or another module) shows up too.
        lines = lib.splitString "\n" h.config.systemd.units."sssd.service".text;
        only = key: value: lib.filter (lib.hasPrefix "${key}=") lines == [ "${key}=${value}" ];
      in
      !(
        only "Restart" "on-failure"
        && only "RestartSec" "30s"
        && only "StartLimitIntervalSec" "0"
        && lib.filter (lib.hasPrefix "RestartMode=") lines == [ ]
      )
    ) joined
  );
in
assert lib.assertMsg (joined != { }) "ad-join: no host joins patchwork.internal";
assert lib.assertMsg (bad == [ ]) "ad-join: sssd does not restart on failure on ${toString bad}";
pkgs.runCommand "ad-join" { } ''
  echo "sssd restarts on failure on: ${toString (lib.attrNames joined)}"
  touch $out
''
