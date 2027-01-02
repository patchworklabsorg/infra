# NixOS VM test for the partner's busy times: warp writes the files, weft takes
# them, and nobody else can (hosts/warp/partner-busy.nix, hosts/weft/partner-busy.nix).
#   nix build .#checks.<system>.partner-busy
{ pkgs, ... }:
let
  inherit (pkgs) lib;
  # The test's own files in place of the agenix secrets, and only as much of the
  # Krater module as weft's file sets.
  stubs = {
    options.age.secrets = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              file = lib.mkOption { type = lib.types.path; };
              mode = lib.mkOption { type = lib.types.str; };
              path = lib.mkOption {
                type = lib.types.str;
                default = "/etc/test-secrets/${name}";
              };
            };
          }
        )
      );
      default = { };
    };
    options.patchwork.services.krater-production.compute = {
      partnerSitesFile = lib.mkOption { default = "/sites.json"; };
      partnerBusyDir = lib.mkOption { default = null; };
    };
  };
  address = ip: {
    networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
      {
        address = ip;
        prefixLength = 24;
      }
    ];
  };
  secret = text: {
    mode = "0400";
    inherit text;
  };
in
pkgs.testers.runNixOSTest {
  name = "partner-busy";

  nodes = {
    warp = {
      imports = [
        stubs
        (address "10.90.3.56")
        ../hosts/warp/partner-busy.nix
      ];
      # As in hosts/warp/configuration.nix, for every address of this test.
      services.nginx = {
        enable = true;
        commonHttpConfig = ''
          set_real_ip_from 0.0.0.0/0;
          real_ip_header X-Forwarded-For;
        '';
      };
      # In place of the private script. It fails without its login or its config.
      environment.etc = {
        "test-secrets/krater-partner-busy-script" = secret ''
          import json, os, sys, tempfile
          from datetime import datetime, timedelta
          from zoneinfo import ZoneInfo
          config = json.load(open(sys.argv[1]))
          assert json.load(open(config["login_file"]))["password"] == "test"
          now = datetime.now(ZoneInfo("America/New_York"))
          handle, new = tempfile.mkstemp(dir=config["out_dir"], prefix=".busy-")
          with os.fdopen(handle, "w") as file:
              json.dump({"fetched_at": now.isoformat(), "until": (now + timedelta(days=9)).isoformat(), "busy": []}, file)
          os.chmod(new, 0o644)
          os.replace(new, config["out_dir"] + "/PTN-1234.json")
        '';
        "test-secrets/krater-partner-busy-config" = secret (
          builtins.toJSON {
            login_file = "/run/credentials/krater-partner-busy.service/login";
            out_dir = "/var/lib/krater-partner-busy";
          }
        );
        "test-secrets/krater-partner-busy-login" = secret (builtins.toJSON { password = "test"; });
      };
    };
    weft.imports = [
      stubs
      (address "10.90.3.61")
      ../hosts/weft/partner-busy.nix
    ];
    other = address "10.90.3.60";
  };

  testScript = ''
    DIR = "/var/lib/krater-partner-busy"
    FILE = f"{DIR}/PTN-1234.json"
    RUN = "systemctl start krater-partner-busy.service"
    start_all()
    warp.wait_for_unit("nginx.service")
    warp.wait_for_open_port(8090)
    for machine in (warp, weft, other):
        machine.wait_for_unit("multi-user.target")
    # The test starts the runs itself.
    for machine in (warp, weft):
        machine.succeed("systemctl stop krater-partner-busy.timer krater-partner-busy.service")
        machine.succeed(f"rm -f {DIR}/PTN-*")

    with subtest("nothing to take yet"):
        weft.fail(RUN)

    with subtest("warp writes a file and weft takes it, with its time"):
        warp.succeed(RUN)
        weft.succeed(RUN)
        look = f"sha256sum < {FILE}; stat -c %Y {FILE}"
        assert warp.succeed(look) == weft.succeed(look)
        # Krater's containers read it as uid 999.
        assert weft.succeed(f"stat -c %a {FILE}").strip() == "644"

    with subtest("weft keeps its file when warp has a broken one or doesn't answer"):
        # Another site's broken file doesn't hold up this one.
        warp.succeed(f"echo '{{' > {DIR}/PTN-0001.json; touch -d '1 hour ago' {FILE}")
        weft.fail(RUN)
        assert warp.succeed(look) == weft.succeed(look)
        weft.fail(f"test -e {DIR}/PTN-0001.json")
        warp.succeed(f"rm {DIR}/PTN-0001.json")
        before = weft.succeed(look)
        warp.succeed(f"echo '{{' > {FILE}")
        weft.fail(RUN)
        assert before == weft.succeed(look)
        warp.succeed("systemctl stop nginx.service")
        weft.fail(RUN)
        assert before == weft.succeed(look)
        assert weft.succeed(f"ls -A {DIR}").split() == ["PTN-1234.json"]
        warp.succeed("systemctl start nginx.service")
        warp.wait_for_open_port(8090)

    with subtest("only weft may ask"):
        ask = "curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://10.90.3.56:8090/"
        assert weft.succeed(ask) == "200"
        other.fail(ask)
        # nginx refuses it too, should the firewall be open.
        warp.succeed("iptables -I INPUT -p tcp --dport 8090 -j ACCEPT")
        assert other.succeed(ask) == "403"
        assert other.succeed(f"{ask} -H 'X-Forwarded-For: 10.90.3.61'") == "403"
  '';
}
