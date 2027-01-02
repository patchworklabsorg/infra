# modules/emojibot in a VM, with a stand-in for slack.com: the bot runs under
# the unit's sandbox, nginx passes only /slack, a request needs a signature,
# and the session cookie goes to no host but Slack's.
#   nix build .#checks.x86_64-linux.emojibot
{ pkgs }:
let
  certs = pkgs.runCommand "fake-slack-cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 36500 -subj /CN=slack.com \
      -addext "subjectAltName=DNS:slack.com,DNS:files.slack.com,DNS:evil.example,DNS:test.slack.com" \
      -keyout $out/key.pem -out $out/cert.pem
  '';
  message =
    name: url:
    pkgs.writers.writeJSON "${name}.json" {
      type = "event_callback";
      team_id = "T1";
      event = {
        type = "message";
        subtype = "file_share";
        channel = "C1";
        user = "U9";
        ts = "1.0";
        text = name;
        files = [
          {
            id = name;
            name = "a.png";
            mimetype = "image/png";
            url_private = url;
          }
        ];
      };
    };
  challenge = pkgs.writers.writeJSON "challenge.json" {
    type = "url_verification";
    challenge = "abc123";
  };
in
pkgs.testers.runNixOSTest {
  name = "emojibot";
  nodes.machine = { pkgs, ... }: {
    environment.systemPackages = [
      pkgs.openssl
      # post <file> [<secret>]: signs the body in the file as Slack does, and
      # posts it through nginx.
      (pkgs.writeShellScriptBin "post" ''
        body=$(cat "$1")
        ts=$(date +%s)
        sig=$(printf 'v0:%s:%s' "$ts" "$body" | openssl dgst -sha256 -hmac "''${2:-testsecret}" | sed 's/.*= //')
        curl -s -w ' %{http_code}' -H 'Host: bot.test' -H 'Content-Type: application/json' \
          -H "X-Slack-Request-Timestamp: $ts" -H "X-Slack-Signature: v0=$sig" --data-raw "$body" http://127.0.0.1/slack
      '')
    ];
    imports = [ ../modules/emojibot ];
    networking.hosts."127.0.0.1" = [
      "slack.com"
      "files.slack.com"
      "test.slack.com"
      "evil.example"
    ];
    environment.etc."emojibot-env".text = ''
      SLACK_SIGNING_SECRET=testsecret
      SLACK_BOT_TOKEN=xoxb-test
      SLACK_BOT_USER_TOKEN=xoxc-test
      SLACK_COOKIE="d=xoxd-test"
      SLACK_APP_TOKEN=xapp-test
      NODE_EXTRA_CA_CERTS=${certs}/cert.pem
    '';
    patchwork.services.emojibot = {
      enable = true;
      domain = "bot.test";
      port = 3011;
      workspace = "test";
      teamId = "T1";
      channel = "C1";
      admins = [ "U1" ];
      environmentFile = "/etc/emojibot-env";
    };
    services.nginx = {
      enable = true;
      commonHttpConfig = ''
        log_format fake '$host $uri "$http_cookie"';
      '';
      virtualHosts."slack.com" = {
        serverAliases = [
          "files.slack.com"
          "test.slack.com"
          "evil.example"
        ];
        onlySSL = true;
        sslCertificate = "${certs}/cert.pem";
        sslCertificateKey = "${certs}/key.pem";
        extraConfig = ''
          access_log /var/log/nginx/fake.log fake;
          default_type application/json;
        '';
        locations."/".return =
          ''200 '{"ok":true,"user_id":"UB","bot_id":"B1","team_id":"T1","ts":"2.0"}' '';
      };
    };
  };
  testScript = ''
    machine.wait_for_unit("nginx.service")
    machine.wait_for_unit("emojibot.service")
    machine.wait_for_open_port(3011)

    assert machine.succeed("post ${challenge}") == "abc123 200"
    assert machine.succeed("post ${challenge} wrong").endswith(" 401")
    for path in ["/", "/health"]:
        code = machine.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' -H 'Host: bot.test' http://127.0.0.1{path}")
        assert code == "404", f"{path}: {code}"
    machine.succeed("curl -sf http://127.0.0.1:3011/health | grep healthy")

    # A file on another host gets no request. One in Slack gets the cookie.
    machine.succeed("post ${message "evil" "https://evil.example/a.png"}")
    machine.wait_until_succeeds("journalctl -u emojibot | grep 'not stored in Slack'")
    machine.succeed("post ${message "good" "https://files.slack.com/a.png"}")
    machine.wait_until_succeeds("grep -F 'files.slack.com /a.png \"d=xoxd-test\"' /var/log/nginx/fake.log")
    machine.fail("grep evil.example /var/log/nginx/fake.log")
    assert machine.succeed("systemctl show -P NRestarts emojibot").strip() == "0"
  '';
}
