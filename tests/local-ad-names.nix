# Checks that no local account on a host that joins patchwork.internal has
# the name of an AD account in ad/org.json. sssd resolves plain AD names
# (use_fully_qualified_names = False), so an AD account with a local name can
# add its SSH keys or its password to the local account. A disabled AD
# account counts too. Evaluation only.
#   nix build .#checks.<system>.local-ad-names
{ pkgs, hosts }:
let
  inherit (pkgs) lib;
  org = builtins.fromJSON (builtins.readFile ../ad/org.json);
  sams = map (u: lib.toLower u.sam) org.users;
  joined = lib.filterAttrs (
    _: h: h.config ? patchwork && h.config.patchwork ? ad && h.config.patchwork.ad.enable
  ) hosts;
  clashes = lib.concatLists (
    lib.mapAttrsToList (
      host: h:
      map (name: "${host}:${name}") (
        lib.filter (name: lib.elem (lib.toLower name) sams) (lib.attrNames h.config.users.users)
      )
    ) joined
  );
in
assert lib.assertMsg (joined != { }) "local-ad-names: no host joins patchwork.internal";
assert lib.assertMsg (
  clashes == [ ]
) "local-ad-names: local accounts with an AD account's name (host:name): ${toString clashes}";
pkgs.runCommand "local-ad-names" { } ''
  echo "no local account has an AD name on: ${toString (lib.attrNames joined)}"
  touch $out
''
