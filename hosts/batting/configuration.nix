# batting — Quilt host (pve01 VMID 360, 10.90.3.60, 4 GB)
#
# One app per VM. Sudo and the docker group are root here, so only the
# break-glass admins (modules/common) and lnx-batting-admins get them. Only this
# host's key decrypts the Quilt secrets.
# Public traffic arrives from alastor over the tailnet
# (nixosModules.edge-alastor) as plain HTTP to nginx on tailscale0:80.
#
# Tailnet tags: tag:patchwork (ssh from admins, port 80 from alastor) and
# tag:patchwork-quilt. The policy in jaspermayone/infra lets tag:patchwork-quilt
# reach seam:5432 (prod) and hem:5433 (staging) only.
{ config, ... }:
{
  imports = [
    ../app-host.nix
    ../proxmox-vm.nix
    ../../modules/common
    ./quilt.nix
  ];

  networking.hostName = "batting";
  patchwork.lanAddress = "10.90.3.60";
  patchwork.banner.role = "quilt host";

  virtualisation.docker.enable = true;

  # The lab hosts do not use MagicDNS (modules/common, --accept-dns=false),
  # so *.ts.net names do not resolve here. The Quilt env files connect to
  # seam and hem by tailnet name. The containers use the host network, and
  # Docker copies this /etc/hosts into each one at start. If seam or hem
  # joins the tailnet again, its address changes: update it here (and the
  # pw-seam / pw-hem aliases in jaspermayone/infra tailscale/policy.hujson).
  networking.hosts = {
    "100.87.183.57" = [ "seam.wildebeest-stargazer.ts.net" ];
    "100.67.124.123" = [ "hem.wildebeest-stargazer.ts.net" ];
  };

  # 4 GB and four Rails processes: zram gives room for a deploy or an image
  # pull without the OOM killer.
  zramSwap.enable = true;

  services.nginx.virtualHosts = {
    quilt = {
      serverName = "quilt.patchworklabs.org";
      locations."/".proxyPass = "http://127.0.0.1:${toString config.patchwork.services.quilt.port}";
    };
    quilt-staging = {
      serverName = "quilt-staging.patchworklabs.org";
      locations."/".proxyPass =
        "http://127.0.0.1:${toString config.patchwork.services.quilt.staging.port}";
    };
  };

  system.stateVersion = "26.05";
}
