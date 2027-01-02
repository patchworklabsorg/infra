# NixOS VM test for modules/ad-join while loom and spindle are down. The VMs
# have no route to a DC, so every AD call fails, as in the 2026-12-07 outage.
#
#   joined: has a keytab. sssd fails and retries. Local users still pass the
#           PAM account check of sshd and log in over SSH. A user that is not
#           in /etc/passwd, and the console login, still go through pam_sss
#           and fail.
#   fresh:  has no keytab. A stub adcli fails the first join and the test of
#           the second, so ad-join retries twice. The third join is good,
#           and ad-join starts sssd.
#   byhand: has no keytab, and every join of the stub adcli fails. A keytab
#           from a join by hand ends the retries, stays, and starts sssd.
#
#   nix build .#checks.<system>.ad-join-outage
{ pkgs }:
let
  # nixpkgs' test key pair. A key built in the test would need
  # import-from-derivation to reach authorizedKeys at evaluation time.
  # Not "${pkgs.path}/...": that is a store copy, which `nix flake check --no-build`
  # cannot import.
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  # Each node takes its own pkgs: on a Mac, the outer one is for the test driver.
  common =
    { lib, pkgs, ... }:
    {
      imports = [
        ../modules/ad-join
        # In place of agenix, which has no key in the VM.
        {
          options.age.secrets = lib.mkOption { type = lib.types.attrsOf (lib.types.attrsOf lib.types.raw); };
          config.age.secrets.ad-join.path = "/etc/ad-join-password";
        }
      ];
      environment.etc."ad-join-password".text = "not-the-password";
      services.openssh.enable = true;
      users.users.alice = {
        isNormalUser = true;
        openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
      };
      environment.systemPackages = [
        pkgs.pamtester
        pkgs.python3
      ];
      # A PAM service with strict access and no pam_localuser line: the
      # stack before this change. It must fail for alice, or the test proves
      # nothing.
      security.pam.services.strict-only.sssdStrictAccess = true;
      # A user that NSS knows and /etc/passwd does not, like an AD user.
      services.userdbd.enable = true;
      environment.etc."userdb/ghost.user".text = builtins.toJSON {
        userName = "ghost";
        uid = 4242;
        gid = 100;
        disposition = "regular";
      };
      # No DNS: the DC names do not resolve, so each AD call fails at once.
      networking.nameservers = lib.mkForce [ ];
    };
in
pkgs.testers.runNixOSTest {
  name = "ad-join-outage";

  nodes.joined =
    { ... }:
    {
      imports = [ common ];
      # A keytab from an earlier join. Its content does not matter: sssd
      # cannot reach a DC anyway.
      system.activationScripts.fakeKeytab = ''
        printf '\x05\x02' > /etc/krb5.keytab
        chmod 600 /etc/krb5.keytab
      '';
    };

  nodes.fresh =
    { lib, pkgs, ... }:
    let
      # Join 1 fails with no keytab. Join 2 writes the keytab, and its
      # testjoin fails (a partial join). Join 3 writes the keytab and tests
      # good. Counts go to /run/adcli-<command>.
      adcli = pkgs.writeShellScriptBin "adcli" ''
        n=$(( $(cat /run/adcli-$1 2>/dev/null || echo 0) + 1 ))
        echo $n > /run/adcli-$1
        case "$1:$n" in
          join:1) exit 1 ;;
          join:*) printf '\x05\x02' > /etc/krb5.keytab ;;
          testjoin:1) exit 1 ;;
        esac
        exit 0
      '';
    in
    {
      imports = [ common ];
      systemd.services.ad-join = {
        # Before the real adcli. mkForce would also drop coreutils.
        path = lib.mkBefore [ adcli ];
        serviceConfig.RestartSec = lib.mkForce "5s";
      };
    };

  nodes.byhand =
    { lib, pkgs, ... }:
    {
      imports = [ common ];
      systemd.services.ad-join = {
        path = lib.mkBefore [
          (pkgs.writeShellScriptBin "adcli" ''
            echo "$1" >> /run/adcli-calls
            exit 1
          '')
        ];
        serviceConfig.RestartSec = lib.mkForce "5s";
      };
    };

  testScript = ''
    start_all()

    # joined: sssd fails and systemd keeps restarting it.
    joined.wait_for_unit("multi-user.target")
    joined.wait_until_succeeds(
        "test $(systemctl show sssd -p NRestarts --value) -ge 1", timeout=180
    )
    joined.fail("systemctl is-active sssd")
    # The retry loop does not hold up boot.
    joined.succeed("systemctl is-active systemd-user-sessions")

    # On weft, pam_sss got "Connection refused" from a stale socket of the
    # dead sssd, which counts as a system error. Make that socket here.
    joined.succeed(
        "mkdir -p /var/lib/sss/pipes && rm -f /var/lib/sss/pipes/pam"
        " && python3 -c 'import socket;"
        " socket.socket(socket.AF_UNIX).bind(\"/var/lib/sss/pipes/pam\")'"
    )

    # Local users pass the account check of sshd and login with sssd down.
    joined.succeed("pamtester sshd alice acct_mgmt")
    # The console login keeps strict access.
    joined.fail("pamtester login alice acct_mgmt")
    # A local user gets no keys from sssd, even when AD has the same name. A
    # stub stands in for the sssd lookup, which has no answer here.
    joined.succeed(
        "printf '#!/bin/sh\\necho SSHKey:from-ad\\n' > /tmp/lookup && chmod +x /tmp/lookup"
        " && sed 's|/nix/store/[^ ]*/sss_ssh_authorizedkeys|/tmp/lookup|'"
        " /etc/ssh/authorized_keys_command > /tmp/keys"
    )
    joined.succeed('test -z "$(sh /tmp/keys alice)"')
    joined.succeed('test "$(sh /tmp/keys ghost)" = from-ad')
    # The stack without pam_localuser refuses alice: that was the outage.
    joined.fail("pamtester strict-only alice acct_mgmt")
    # A user that is not local still goes through pam_sss and fails.
    joined.succeed("getent passwd ghost")
    joined.succeed("! grep -q ghost /etc/passwd")
    # pam_unix refuses ghost too (no shadow entry), so look for pam_sss.
    asked_sssd = "journalctl -b | grep -F 'pam_sss(sshd:account)'"
    joined.fail(asked_sssd)
    joined.fail("pamtester sshd ghost acct_mgmt")
    joined.wait_until_succeeds(asked_sssd, timeout=10)

    # A manual stop of sssd holds.
    joined.succeed("systemctl stop sssd")
    joined.sleep(5)
    joined.fail("systemctl is-active sssd")
    joined.succeed("test $(systemctl show sssd -p ActiveState --value) = inactive")

    # A real SSH login as the local user. -n: ssh must not read the stdin of
    # the test shell, or the test can hang.
    joined.wait_for_unit("sshd.service")
    joined.succeed("install -m 600 ${keys.snakeOilPrivateKey} /tmp/id")
    joined.succeed(
        "ssh -n -i /tmp/id -o StrictHostKeyChecking=no -o BatchMode=yes"
        " alice@localhost true"
    )

    # fresh: join 1 fails, join 2 fails its test and loses its keytab, join
    # 3 succeeds, and sssd starts.
    fresh.wait_for_unit("multi-user.target")
    fresh.wait_until_succeeds("systemctl is-active ad-join", timeout=180)
    fresh.succeed("test $(cat /run/adcli-join) -eq 3")
    fresh.succeed("test $(cat /run/adcli-testjoin) -eq 2")
    fresh.succeed("test -e /etc/krb5.keytab")
    fresh.wait_until_succeeds(
        "test $(systemctl show sssd -p ExecMainStartTimestampMonotonic --value) -gt 0",
        timeout=60,
    )
    fresh.succeed("pamtester sshd alice acct_mgmt")

    # byhand: a keytab made between two retries.
    byhand.wait_until_succeeds("test $(grep -c join /run/adcli-calls) -ge 2", timeout=180)
    byhand.wait_until_succeeds(
        "test $(systemctl show ad-join -p SubState --value) = auto-restart", timeout=30
    )
    byhand.fail("test -e /etc/krb5.keytab")
    byhand.succeed("echo by-hand > /etc/krb5.keytab")
    byhand.wait_until_succeeds("systemctl is-active ad-join", timeout=60)
    byhand.wait_until_succeeds(
        "test $(systemctl show sssd -p ExecMainStartTimestampMonotonic --value) -gt 0",
        timeout=60,
    )
    byhand.succeed("grep -q by-hand /etc/krb5.keytab")
  '';
}
