# weft — Krater host (pve01 VMID 361, 10.90.3.61, 4 GB, 500 GB disk)
#
# One app per VM. Sudo and the docker group are root here, so only the
# break-glass admins (modules/common) and lnx-weft-admins get them. Only this
# host's key decrypts the Krater secrets (staging and production).
# Public traffic arrives from alastor over the tailnet
# (nixosModules.edge-alastor) as plain HTTP to nginx on tailscale0:80.
#
# Tailnet tags: tag:patchwork (ssh from admins, port 80 from alastor) and
# tag:patchwork-krater. The policy in jaspermayone/infra lets tag:patchwork-krater
# reach hem:5432 (central staging) and skein:5432 (central production). Krater
# staging uses hem only, and Krater production uses skein only (./krater.nix).
#
# Built on 2026-10-22 with `qm create`, `tofu import` and nixos-anywhere. Its
# host key is a recipient of ad-join.age (AD logon).
{ config, lib, ... }:
let
  krater = config.patchwork.services.krater;
  kraterProd = config.patchwork.services.krater-production;
  listen = [
    {
      addr = "0.0.0.0";
      port = 80;
    }
  ];
  # The portal and its SeaweedFS S3 gateway. Browsers upload screenshots to
  # the gateway, and rented machines their checkpoints and outputs: no size
  # limit here (Cloudflare caps a request at 100 MB), and no buffering of the
  # request on disk.
  kraterVhosts = name: k: {
    ${name} = {
      serverName = k.domain;
      inherit listen;
      locations = {
        "/" = {
          # Blue/green (modules/krater, "Blue/green portal"): the slot serving now, from the upstream
          # below, which each deploy switches.
          proxyPass =
            if k.blueGreen.enable then "http://${name}-web" else "http://127.0.0.1:${toString k.port}";
          # More than the 1 MB nginx default, for form posts to the portal.
          extraConfig = "client_max_body_size 50m;";
        };
      }
      // lib.optionalAttrs k.shellGateway.enable (gatewayLocations k);
    };
    "${name}-storage" = {
      serverName = k.storage.domain;
      inherit listen;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString k.storage.port}";
        extraConfig = ''
          client_max_body_size 0;
          proxy_request_buffering off;
          proxy_buffering off;
        '';
      };
    };
  };
  # The shell gateway's two WebSocket paths (Krater's docs/compute/shell.md), exactly: the rest of /shell/ and
  # /runner/ stays with the portal, /runner/v1/shell/ended and /shell/v1/accept too. The gateway pings every 30 s,
  # so a quiet shell stays open; Cloudflare's own limit is 100 s. proxyWebsockets sets headers in the location,
  # which drops the ones from commonHttpConfig below, so they are set here again.
  gatewayLocations =
    k:
    lib.genAttrs [ "= /shell/v1/connect" "= /runner/v1/shell" ] (_: {
      proxyPass = "http://127.0.0.1:${toString k.shellGateway.port}";
      proxyWebsockets = true;
      extraConfig = ''
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
        proxy_set_header X-Forwarded-Host $host;
        proxy_buffering off;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
      '';
    });
  # The upstream a blue/green instance's deploys switch (modules/krater).
  kraterUpstream =
    name: k:
    lib.optionalString (k.enable && k.blueGreen.enable) ''
      upstream ${name}-web {
        include ${k.blueGreen.upstreamFile};
      }
    '';
in
{
  imports = [
    ../proxmox-vm.nix
    ../../modules/common
    ./krater.nix
    ./partner-busy.nix
  ];

  networking.hostName = "weft";

  # Keep glibc's 5-second default here. Krater's containers are on a Docker
  # network: they copy these options, but their only server is Docker's own
  # resolver, which waits about 4 seconds for a dead DC before it asks the next
  # one. With a shorter timeout every lookup fails while one DC is hung
  # (measured on 2026-12-24, patchworklabsorg/infra#141).
  networking.resolvconf.extraOptions = lib.mkForce [ ];

  # Krater writes 150 to 300 MB a day, so this keeps about 6 to 13 days. The
  # limit in modules/common keeps about half of that.
  services.journald.extraConfig = "SystemMaxUse=2G";
  patchwork.lanAddress = "10.90.3.61";
  patchwork.banner.role = "krater host";

  virtualisation.docker.enable = true;

  # 4 GB, a Python portal and worker, SeaweedFS, and image builds on the host:
  # zram gives room for a build without the OOM killer.
  zramSwap.enable = true;

  # The disk is 500 GB (terraform/proxmox/variables.tf; it was 40 GB at the
  # install). Proxmox grows the virtual disk in place, but the GPT root
  # partition and its ext4 keep their old size until these run: on each boot,
  # growpart grows the root partition to the end of the disk, then
  # systemd-growfs grows ext4 online. Both do nothing once it's full size.
  boot.growPartition = true;
  fileSystems."/".autoResize = true;

  services.nginx = {
    enable = true;
    # Config changes reload nginx rather than restart it: no dropped connections when a host deploy
    # changes a vhost.
    enableReload = true;
    appendHttpConfig = kraterUpstream "krater" krater + kraterUpstream "krater-prod" kraterProd;
    # Only alastor reaches this, over the tailnet. alastor terminated TLS and
    # set X-Forwarded-For and X-Forwarded-Proto (https). Pass the proto on as
    # it is (recommendedProxySettings would set http), and append alastor's
    # address to X-Forwarded-For. No real_ip here: Krater reads the client
    # from X-Forwarded-For itself (KRATER_TRUSTED_PROXY_COUNT in ./krater.nix).
    commonHttpConfig = ''
      proxy_set_header Host $host;
      proxy_set_header X-Real-IP $remote_addr;
      proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
      proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
      proxy_set_header X-Forwarded-Host $host;
    '';
    # Krater's hostnames, each instance only while it is on (./krater.nix).
    virtualHosts = lib.mkMerge [
      {
        # An unknown Host, or a name whose instance is off, gets no answer
        # (444): it never falls through to the first vhost, the staging portal.
        catch-all = {
          default = true;
          serverName = "_";
          inherit listen;
          locations."/".return = "444";
        };
      }
      (lib.mkIf krater.enable (kraterVhosts "krater" krater))
      (lib.mkIf kraterProd.enable (kraterVhosts "krater-prod" kraterProd))
    ];
  };
  # nginx is a host service, so the NixOS firewall applies to it (Docker's
  # published ports would bypass it). Open only on the tailnet.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 80 ];

  system.stateVersion = "26.05";
}
