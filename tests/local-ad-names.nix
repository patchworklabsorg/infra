# Checks that no local account or group on a host that joins
# patchwork.internal has the name of an AD account or group in ad/org.json. sssd resolves plain AD names
# (use_fully_qualified_names = False), so an AD account with a local name can
# add its SSH keys or its password to the local account. A disabled AD
# account counts too. Evaluation only.
#   nix build .#checks.<system>.local-ad-names
{ pkgs, hosts }:
let
  inherit (pkgs) lib;
  org = builtins.fromJSON (builtins.readFile ../ad/org.json);
  sams = map (u: lib.toLower u.sam) org.users;
  # AD groups also resolve by plain name, and sudo matches groups by name
  # (%wheel). lnx-{host}-* groups are left out: no local group uses that form.
  adGroups = map (g: lib.toLower g.name) (org.roleGroups ++ org.resourceGroups);
  joined = lib.filterAttrs (
    _: h: h.config ? patchwork && h.config.patchwork ? ad && h.config.patchwork.ad.enable
  ) hosts;
  clashes = lib.concatLists (
    lib.mapAttrsToList (
      host: h:
      map (name: "${host}:${name}") (
        lib.filter (name: lib.elem (lib.toLower name) sams) (
          lib.mapAttrsToList (_: u: u.name) h.config.users.users
        )
      )
    ) joined
  );
  groupClashes = lib.concatLists (
    lib.mapAttrsToList (
      host: h:
      map (name: "${host}:${name}") (
        lib.filter (name: lib.elem (lib.toLower name) adGroups) (
          lib.mapAttrsToList (_: g: g.name) h.config.users.groups
        )
      )
    ) joined
  );
in
assert lib.assertMsg (joined != { }) "local-ad-names: no host joins patchwork.internal";
assert lib.assertMsg (
  clashes == [ ]
) "local-ad-names: local accounts with an AD account's name (host:name): ${toString clashes}";
assert lib.assertMsg (
  groupClashes == [ ]
) "local-ad-names: local groups with an AD group's name (host:name): ${toString groupClashes}";
pkgs.runCommand "local-ad-names" { } ''
  echo "no local account has an AD name on: ${toString (lib.attrNames joined)}"
  touch $out
''
