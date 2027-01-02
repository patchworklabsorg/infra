# Checks that sssd restarts by itself, every 30s with no start limit, that
# the sshd pam_localuser line skips exactly the pam_sss line, and that
# authorized_keys_command gives local names no AD keys, on every host that
# joins patchwork.internal. When sssd stays failed, sshd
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
  # True if the account line after the one with module `a` has module `b`.
  accountNext =
    a: b: text:
    let
      account = lib.filter (lib.hasPrefix "account ") (lib.splitString "\n" text);
      i = lib.lists.findFirstIndex (l: lib.hasInfix "/${a}" l) null account;
    in
    i != null && i + 1 < lib.length account && lib.hasInfix "/${b}" (lib.elemAt account (i + 1));
  keysGuarded =
    text:
    let
      parts = lib.splitString "sss_ssh_authorizedkeys" text;
    in
    lib.length parts == 2
    && lib.hasInfix "/etc/passwd" (lib.head parts)
    && lib.hasInfix "exit 0" (lib.head parts);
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
        # success=1 in the pam_localuser line skips the next line, which must
        # be the pam_sss account line.
        && accountNext "pam_localuser.so" "pam_sss.so" h.config.security.pam.services.sshd.text
        && lib.hasInfix "account [success=1 default=ignore] " h.config.security.pam.services.sshd.text
        # With passwords on, an AD password would open a local account of the
        # same name, because pam_localuser skips the AD access check.
        && h.config.services.openssh.settings.PasswordAuthentication == false
        && h.config.services.openssh.settings.KbdInteractiveAuthentication == false
        # A local name gets no keys from AD: the /etc/passwd test comes
        # before the sssd lookup.
        && keysGuarded h.config.environment.etc."ssh/authorized_keys_command".text
      )
    ) joined
  );
in
assert lib.assertMsg (joined != { }) "ad-join: no host joins patchwork.internal";
assert lib.assertMsg (
  bad == [ ]
) "ad-join: wrong sssd restart policy or sshd PAM order on ${toString bad}";
pkgs.runCommand "ad-join" { } ''
  echo "sssd restarts on failure on: ${toString (lib.attrNames joined)}"
  touch $out
''
