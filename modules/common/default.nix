# Base for every Patchwork NixOS host: accounts, SSH, sudo, Nix, Tailscale,
# the Proxmox guest agent, the patchwork.internal join (modules/ad-join) and
# the switch to each new commit on main (modules/auto-upgrade).
# Each host in hosts/ imports this.
#
# The local accounts below are the break-glass way in. Staff log in with their
# AD account (modules/ad-join).
#
# Login is by SSH key only (patchworklabsorg/core#9). With mutableUsers = false
# and no password set, no account can log in with a password, so sudo cannot
# ask for one and wheel members use it without.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.patchwork;

  keys = import ./keys.nix;
in
{
  imports = [
    ../ad-join
    ../auto-upgrade
  ];

  options.patchwork = {
    admins = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (builtins.attrNames keys));
      default = [
        "jsp"
        "krn"
      ];
      description = "Accounts in wheel. Every host gets these.";
    };

    members = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (builtins.attrNames keys));
      default = [ ];
      example = [ "dom" ];
      description = "Accounts without wheel. Only hosts where members run their own things set this.";
    };

    lanAddress = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "10.90.3.55";
      description = ''
        Static address on ens18 (/24). Infra hosts sit in .1-.99, which the
        PW DHCP scope excludes, so they cannot use DHCP. null means DHCP.
      '';
    };

    lanGateway = lib.mkOption {
      type = lib.types.str;
      # PW-Servers, renumbered from 10.100.90.0/24 on 2026-12-17
      # (jaspermayone/infra docs/renumber-core.md).
      default = "10.90.3.1";
      description = "Default gateway when lanAddress is set.";
    };

    lanNameservers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # loom and spindle, the patchwork.internal DCs. They answer for the
      # forest and forward everything else. Do not add a resolver from another
      # VLAN as a fallback: across the zone firewall it blackholes rather than
      # refuses, and every lookup waits for the timeout (see saker and the mrm
      # hosts in jaspermayone/infra).
      default = [
        "10.90.3.10"
        "10.90.3.11"
      ];
      description = "DNS servers for the lab interface.";
    };
  };

  config = {
    networking = {
      useDHCP = false;
      interfaces.ens18 =
        if cfg.lanAddress == null then
          { useDHCP = true; }
        else
          {
            ipv4.addresses = [
              {
                address = cfg.lanAddress;
                prefixLength = 24;
              }
            ]
            # Renumber bridge (jaspermayone/infra docs/renumber-core.md): the
            # old 10.100.90.x address stays as a second /24, and the gateway
            # routes it here, until no client uses it. Remove with the bridges.
            ++ lib.optional (lib.hasPrefix "10.90.3." cfg.lanAddress) {
              address = "10.100.90." + lib.removePrefix "10.90.3." cfg.lanAddress;
              prefixLength = 24;
            };
          };
      defaultGateway = lib.mkIf (cfg.lanAddress != null) {
        address = cfg.lanGateway;
        interface = "ens18";
      };
      dhcpcd.wait = "background";
      dhcpcd.extraConfig = ''
        nooption domain_name_servers, domain_search
        clientid
      '';
      nameservers = cfg.lanNameservers;
      search = [ "patchwork.internal" ];
      # glibc asks the servers in order and never marks one as dead. By default
      # it waits 5 seconds for each, so one DC that does not answer makes every
      # lookup slower than the connect timeout of the apps
      # (patchworklabsorg/infra#141). Containers on the host network get these
      # options too. Turn them off on a host with containers on a Docker network
      # (hosts/weft says why).
      resolvconf.extraOptions = [
        "timeout:1"
        "attempts:3"
      ];
      firewall = {
        enable = true;
        allowedTCPPorts = [ 22 ];
        interfaces.tailscale0.allowedTCPPorts = [ 2222 ];
      };
    };

    time.timeZone = "America/New_York";
    i18n.defaultLocale = "en_US.UTF-8";

    boot.loader.grub.enable = true;

    users.mutableUsers = false;
    users.groups.admins = { };
    users.users = lib.genAttrs (cfg.admins ++ cfg.members) (name: {
      isNormalUser = true;
      shell = pkgs.zsh;
      openssh.authorizedKeys.keys = keys.${name};
      extraGroups =
        lib.optionals (lib.elem name cfg.admins) [
          "wheel"
          "admins"
        ]
        ++ lib.optional config.virtualisation.docker.enable "docker";
    });
    security.sudo.wheelNeedsPassword = false;
    programs.zsh.enable = true;

    # 22 is for people: on the LAN it is sshd, and on the tailnet tailscaled
    # answers it (Tailscale SSH, --ssh below). 2222 is sshd on the tailnet
    # only, for deploy-rs (flake.nix deploy.nodes). A deploy that restarts
    # tailscaled would kill a session that runs inside tailscaled, so deploys
    # must not use Tailscale SSH.
    services.openssh = {
      enable = true;
      ports = [
        22
        2222
      ];
      openFirewall = false;
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
      };
    };

    # agenix decrypts with the host key.
    age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

    services.qemuGuest.enable = true;

    # The default is 10% of the disk, up to 4 GB. `systemctl status` and
    # journalctl read the journal, and a big one loads a slow disk so much that
    # sssd cannot start in time (patchworklabsorg/infra#169). Only weft and its
    # chatty apps came near this limit.
    services.journald.extraConfig = lib.mkDefault "SystemMaxUse=1G";

    services.tailscale = {
      enable = true;
      # MagicDNS would take /etc/resolv.conf, and the tailnet has no global
      # nameservers, so lab names would stop resolving. DNS comes from
      # lanNameservers. Same setting as saker and the mrm hosts.
      #
      # --ssh: tailscaled answers port 22 on the tailnet (Tailscale SSH). The
      # ssh rule for tag:patchwork in jaspermayone/infra tailscale/policy.hujson
      # must be live first, or ssh over the tailnet on 22 is refused. sshd
      # still answers on the LAN, and deploy-rs uses sshd on 2222.
      extraSetFlags = [
        "--accept-dns=false"
        "--ssh"
      ];
    };

    nix.settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      trusted-users = [
        "root"
        "@wheel"
      ];
    };
    nix.optimise.automatic = true;
    nix.gc = {
      automatic = true;
      dates = "Sun *-*-* 04:00:00";
      randomizedDelaySec = "30m";
      options = "--delete-older-than 14d";
    };

    environment.systemPackages = with pkgs; [
      vim
      wget
      curl
      git
      htop
      tree
      jq
    ];
  };
}
