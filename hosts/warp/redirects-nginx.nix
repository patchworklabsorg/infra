# nginx virtual hosts for ./redirects.nix. alastor terminates TLS and adds
# HSTS (nixosModules.edge-alastor), then sends plain HTTP over the tailnet.
{ lib, ... }:
{
  services.nginx.virtualHosts = lib.mapAttrs' (
    host: target:
    lib.nameValuePair "redirect-${host}" {
      serverName = host;
      listen = [
        {
          addr = "0.0.0.0";
          port = 80;
        }
      ];
      locations =
        if builtins.isString target then
          { "/".return = "302 ${target}$request_uri"; }
        else
          lib.concatMapAttrs (path: url: {
            "= ${path}".return = "302 ${url}";
            "= ${path}/".return = "302 ${url}";
          }) target
          // {
            "/".return = "404";
          };
    }
  ) (import ./redirects.nix);
}
