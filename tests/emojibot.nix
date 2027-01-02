# modules/emojibot in a VM, with a stand-in for slack.com: the bot runs under
# the unit's sandbox, nginx passes only /slack, a request needs a signature,
# an image is read from Slack with the bot token, and only admins can delete.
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
  # "Delete emoji" in the menu of a message, used by the message's own author.
  deleteBy =
    user:
    pkgs.runCommand "delete-by-${user}" { nativeBuildInputs = [ pkgs.jq ]; } ''
      printf payload= > $out
      jq -j '@json | @uri' ${
        pkgs.writers.writeJSON "delete.json" {
          type = "message_action";
          callback_id = "delete_emoji";
          trigger_id = "by-${user}";
          team.id = "T1";
          user.id = user;
          channel.id = "C1";
          message = {
            type = "message";
            inherit user;
            ts = "1.0";
            text = "weave";
          };
        }
      } >> $out
    '';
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
        type=application/json
        case $body in payload=*) type=application/x-www-form-urlencoded ;; esac
        curl -s -w ' %{http_code}' -H 'Host: bot.test' -H "Content-Type: $type" \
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
        log_format fake '$host $uri "$http_cookie" "$http_authorization" $request_body';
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
        '';
        # nginx reads the body, for the log, only when it passes the request on.
        locations."/".proxyPass = "http://127.0.0.1:81";
      };
      virtualHosts."answer" = {
        listen = [
          {
            addr = "127.0.0.1";
            port = 81;
          }
        ];
        extraConfig = "default_type application/json;";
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

    # A file on another host gets no request. One in Slack gets the
    # bot token, not the cookie.
    machine.succeed("post ${message "evil" "https://evil.example/a.png"}")
    machine.wait_until_succeeds("journalctl -u emojibot | grep 'not stored in Slack'")
    machine.succeed("post ${message "good" "https://files.slack.com/a.png"}")
    machine.wait_until_succeeds("grep -F 'files.slack.com /a.png \"-\" \"Bearer xoxb-test\"' /var/log/nginx/fake.log")
    machine.fail("grep ^evil.example /var/log/nginx/fake.log")

    # The author of a message gets a refusal. An admin gets the delete dialog.
    machine.succeed("post ${deleteBy "U9"}")
    machine.wait_until_succeeds("grep by-U9 /var/log/nginx/fake.log | grep Only")
    machine.fail("grep by-U9 /var/log/nginx/fake.log | grep delete_view")
    machine.succeed("post ${deleteBy "U1"}")
    machine.wait_until_succeeds("grep by-U1 /var/log/nginx/fake.log | grep delete_view")
    assert machine.succeed("systemctl show -P NRestarts emojibot").strip() == "0"
  '';
}
