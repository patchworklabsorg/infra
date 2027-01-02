# Joins the host to the patchwork.internal AD forest with sssd. The NixOS
# copy of roles/linux_ad_join in jaspermayone/infra's Ansible, with the same
# rules, so a NixOS host and an Ubuntu host behave the same way:
#
#   - Only members of lnx-<host>-users may log in, and only by SSH key.
#     Keys come from the user's altSecurityIdentities ("SSHKey:<key>").
#   - Members of lnx-<host>-admins get sudo with their AD password.
#   - Both groups must exist in AD before the host joins. A group that does not
#     resolve denies every AD login and logs nothing. Local accounts
#     (modules/common) still work, so they are the way in to fix it.
#   - sssd does not update DNS. It would register Docker and Tailscale
#     addresses too. Add the host's A record in AD DNS by hand.
#   - The computer object goes in the Member-Servers OU.
#
# The join is one command and needs the svc-lnx-join password, so it runs once
# from ad-join.service, only when /etc/krb5.keytab is missing. sssd starts after
# it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.patchwork.ad;
  host = config.networking.hostName;
  domain = "patchwork.internal";
  realm = lib.toUpper domain;
  # Domain controllers, KDCs and time source. PDC emulator first, as in group_vars/patchwork.yml.
  dcs = [
    "loom.patchwork.internal"
    "spindle.patchwork.internal"
  ];
  # AD groups: members of the first may log in, members of the second get sudo (with their AD password).
  logonGroup = "lnx-${host}-users";
  sudoGroup = "lnx-${host}-admins";
  computerOU = "OU=Servers,OU=Patchwork,DC=patchwork,DC=internal";
  # Seconds that sssd keeps a user or group (its own default). A task runs every
  # 3/4 of this time, as sssd.conf(5) advises, and refreshes entries that expire
  # soon. So name lookups seldom wait for AD. A login still asks AD, and after
  # the DCs were down the next refresh can be a full period away.
  # On 2026-12-29 on weft, lookups were slow, lnx-weft-admins had no name for a
  # moment, and sudo refused a member ("user NOT in sudoers"). An expired entry
  # on a slow disk is the likely cause, not a proven one.
  entryCacheTimeout = 5400;
  # Has join delegation on computerOU.
  joinAccount = "svc-lnx-join";
in
{
  options.patchwork.ad = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Join patchwork.internal. Every Patchwork host does.";
    };
  };

  config = lib.mkIf cfg.enable {
    # The joinAccount password only.
    age.secrets.ad-join.file = ../../secrets/ad-join.age;

    networking.domain = domain;
    # Kerberos refuses a clock more than 5 minutes off. Use the DCs, which the
    # rest of the forest uses too.
    networking.timeServers = dcs;

    security.krb5 = {
      enable = true;
      settings = {
        libdefaults = {
          default_realm = realm;
          dns_lookup_realm = false;
          dns_lookup_kdc = true;
          rdns = false;
          default_tkt_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
          default_tgs_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
          permitted_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
        };
        realms.${realm} = {
          kdc = dcs;
          admin_server = builtins.head dcs;
          default_domain = domain;
        };
        domain_realm = {
          ".${domain}" = realm;
          ${domain} = realm;
        };
      };
    };

    environment.systemPackages = [ pkgs.adcli ];

    systemd.services.ad-join = {
      description = "Join ${domain}";
      wantedBy = [ "multi-user.target" ];
      before = [ "sssd.service" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      # A host that boots while loom and spindle are down cannot join. Try
      # again every 2 minutes until it can, with no start limit.
      # svc-lnx-join is under PSO-Service, which has no lockout (ad/README.md),
      # so the retries cannot lock the account.
      unitConfig = {
        ConditionPathExists = "!/etc/krb5.keytab";
        StartLimitIntervalSec = 0;
      };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = "2min";
        # sssd skipped its start while there was no keytab. sssd-keytab.path
        # is not enough here: it runs once, and a join that failed its test
        # can use up that run.
        ExecStartPost = "${config.systemd.package}/bin/systemctl --no-block start sssd.service";
      };
      path = [ pkgs.adcli ];
      # --ldap-passwd: Server 2025 refuses SASL/GSSAPI for a password join.
      # --stdin-password keeps the password out of the process table.
      script = ''
        # Join and test against the same DC (the PDC emulator). A test
        # against the other DC can run before the new computer account
        # replicates, and then fails with "not found in Kerberos database".
        # $(...) drops the trailing newline, which adcli would keep.
        printf '%s' "$(cat ${config.age.secrets.ad-join.path})" | adcli join ${domain} \
          --domain-controller=${builtins.head dcs} \
          --login-user=${joinAccount} \
          --computer-ou='${computerOU}' \
          --host-fqdn=${host}.${domain} \
          --ldap-passwd \
          --stdin-password
        # A keytab from a join that does not test as good would end the
        # retries (ConditionPathExists above). Remove it, so the next
        # retry joins again.
        if ! adcli testjoin --domain=${domain} --domain-controller=${builtins.head dcs}; then
          rm -f /etc/krb5.keytab
          exit 1
        fi
      '';
    };

    services.sssd = {
      enable = true;
      config = ''
        [sssd]
        domains = ${domain}
        config_file_version = 2
        services = nss, pam, ssh

        [domain/${domain}]
        id_provider = ad
        auth_provider = ad
        chpass_provider = ad
        ad_domain = ${domain}
        krb5_realm = ${realm}
        ad_server = ${lib.concatStringsSep ", " dcs}
        entry_cache_timeout = ${toString entryCacheTimeout}
        refresh_expired_interval = ${toString (entryCacheTimeout * 3 / 4)}
        cache_credentials = True
        krb5_store_password_if_offline = True
        ldap_id_mapping = True
        use_fully_qualified_names = False
        fallback_homedir = /home/%u
        default_shell = /run/current-system/sw/bin/bash
        dyndns_update = False
        ldap_user_extra_attrs = altSecurityIdentities:altSecurityIdentities
        ldap_user_ssh_public_key = altSecurityIdentities
        access_provider = simple
        simple_allow_groups = ${logonGroup}
      '';
    };
    # sssd exits when its AD provider does not start in time, for example when
    # loom and spindle are down or still booting. With sssdStrictAccess, every
    # SSH login (local accounts and the CI deploy keys too) then fails after
    # the banner until someone restarts sssd. On 2026-12-07 a power failure
    # left the DCs stopped for two days. sssd failed at boot and stayed failed
    # after the DCs came back (exit status 1). Restart it every 30s until the
    # DCs answer. nixpkgs allows 5 starts in 50s. A 30s delay stays under that
    # limit, but turn it off anyway, so a shorter delay later cannot stop the
    # retries. The default RestartMode=normal fails the start job before each
    # retry, so the loop does not hold up boot or a switch.
    systemd.services.sssd = {
      after = [ "ad-join.service" ];
      unitConfig = {
        ConditionPathExists = "/etc/krb5.keytab";
        StartLimitIntervalSec = lib.mkForce 0;
      };
      serviceConfig = {
        # nixpkgs sets on-abnormal, which skips the exit code 1 of a provider timeout.
        Restart = lib.mkForce "on-failure";
        RestartSec = "30s";
      };
    };

    # sssd skips its start while /etc/krb5.keytab is missing. Start it when
    # the keytab appears from a join by hand. After its own join, ad-join
    # starts sssd itself.
    #
    # The path unit starts a oneshot helper, not sssd itself. A path unit
    # starts its unit again each time that unit stops while the path exists.
    # With sssd as the unit, a switch would start the old sssd again right
    # after its stop, and a manual stop of sssd would not hold. The helper
    # stays active (RemainAfterExit), so it runs once per boot.
    systemd.paths.sssd-keytab = {
      wantedBy = [ "multi-user.target" ];
      pathConfig = {
        PathExists = "/etc/krb5.keytab";
        Unit = "sssd-keytab.service";
      };
    };
    systemd.services.sssd-keytab = {
      description = "Start sssd when /etc/krb5.keytab exists";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${config.systemd.package}/bin/systemctl --no-block start sssd.service";
      };
    };

    # altSecurityIdentities also holds certificate mappings. Pass on only the
    # SSH keys. sshd refuses a command under /nix/store (group-writable), so
    # it goes in /etc, as services.sssd.sshAuthorizedKeysIntegration does.
    environment.etc."ssh/authorized_keys_command" = {
      mode = "0755";
      # A local account gets only the keys that NixOS gives it. An AD account
      # with the same name must not add its keys, because pam_localuser skips
      # the AD access check for local accounts. tests/local-ad-names.nix stops
      # such a pair in ad/org.json, but not one made by hand in AD.
      text = ''
        #!/bin/sh
        if ${pkgs.gawk}/bin/awk -F: -v u="$1" '$1 == u { f = 1 } END { exit !f }' /etc/passwd; then
          exit 0
        fi
        ${pkgs.sssd}/bin/sss_ssh_authorizedkeys "$1" | ${pkgs.gnused}/bin/sed -n 's/^SSHKey://p'
      '';
    };
    services.openssh = {
      authorizedKeysCommand = "/etc/ssh/authorized_keys_command";
      authorizedKeysCommandUser = "nobody";
    };

    # Without strict access, pam_unix accepts an AD user that sssd's
    # simple_allow_groups refused.
    #
    # Strict access also sends local users through pam_sss. When sssd is down
    # (loom and spindle down), pam_sss returns a system error, and every SSH
    # login fails: the local admins, root's deploys and the CI deploy keys.
    # pam_localuser skips the pam_sss line for a user in /etc/passwd. sshd
    # takes keys only, and a local user gets only the keys that NixOS gives it
    # (see authorized_keys_command above). The console login
    # keeps strict access: it takes AD passwords, so an AD account with a
    # local name must still pass the AD check there.
    security.pam.services.sshd = {
      sssdStrictAccess = true;
      makeHomeDir = true;
      rules.account.localuser = {
        # Directly before pam_sss: success=1 skips exactly one line.
        order = config.security.pam.services.sshd.rules.account.sss.order - 1;
        control = "[success=1 default=ignore]";
        modulePath = "${config.security.pam.package}/lib/security/pam_localuser.so";
      };
    };
    security.pam.services.login.sssdStrictAccess = true;

    security.sudo.extraRules = [
      {
        groups = [ sudoGroup ];
        commands = [ "ALL" ];
      }
    ];
  };
}
