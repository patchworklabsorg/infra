# nginx on an app host (batting, hank, twill). Not for weft: Krater reads
# X-Forwarded-For itself.
#
# Only alastor reaches it, over the tailnet. alastor terminated TLS and set
# X-Forwarded-For and X-Forwarded-Proto (https); pass them on as they are.
# recommendedProxySettings would set X-Forwarded-Proto to http.
{ lib, ... }:
{
  services.nginx = {
    enable = true;
    defaultListen = [
      {
        addr = "0.0.0.0";
        port = 80;
      }
    ];
    # twill sets all of it itself, with its own log format.
    commonHttpConfig = lib.mkDefault ''
      set_real_ip_from 100.64.0.0/10;
      real_ip_header X-Forwarded-For;
      proxy_set_header Host $host;
      proxy_set_header X-Real-IP $remote_addr;
      proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
      proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
      proxy_set_header X-Forwarded-Host $host;
    '';
  };
  # nginx is a host service, so the NixOS firewall applies to it (Docker's
  # published ports would bypass it). Open only on the tailnet.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 80 ];
}
