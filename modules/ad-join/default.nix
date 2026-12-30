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
      unitConfig.ConditionPathExists = "!/etc/krb5.keytab";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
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
        adcli testjoin --domain=${domain} --domain-controller=${builtins.head dcs}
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

    # altSecurityIdentities also holds certificate mappings. Pass on only the
    # SSH keys. sshd refuses a command under /nix/store (group-writable), so
    # it goes in /etc, as services.sssd.sshAuthorizedKeysIntegration does.
    environment.etc."ssh/authorized_keys_command" = {
      mode = "0755";
      text = ''
        #!/bin/sh
        ${pkgs.sssd}/bin/sss_ssh_authorizedkeys "$1" | ${pkgs.gnused}/bin/sed -n 's/^SSHKey://p'
      '';
    };
    services.openssh = {
      authorizedKeysCommand = "/etc/ssh/authorized_keys_command";
      authorizedKeysCommandUser = "nobody";
    };

    # Without strict access, pam_unix accepts an AD user that sssd's
    # simple_allow_groups refused.
    security.pam.services.sshd = {
      sssdStrictAccess = true;
      makeHomeDir = true;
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
