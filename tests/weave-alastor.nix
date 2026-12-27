# Evaluates nixosModules.weave-alastor on a minimal host and checks the AD
# settings: the DC host entries, the mounts and the AD env reach production
# web and worker, none of them reach staging, and db:prepare gets no mounts.
# No VM: the containers need ghcr and the DCs.
#   nix build .#checks.<system>.weave-alastor
{
  pkgs,
  nixosSystem,
  module,
  agenixModule,
}:
let
  inherit (pkgs) lib;
  # The .age files are encrypted to jsp and alastor only.
  dummy = pkgs.writeText "dummy.age" "";
  host =
    (nixosSystem {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        agenixModule
        module
        {
          virtualisation.docker.enable = true;
          age.secrets.weave-env.file = lib.mkForce dummy;
          age.secrets.weave-staging-env.file = lib.mkForce dummy;
          age.secrets.weave-ldap.file = lib.mkForce dummy;
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "nodev";
            fsType = "ext4";
          };
          system.stateVersion = "26.05";
        }
      ];
    }).config;
  svc = host.systemd.services;
  ldap = host.age.secrets.weave-ldap;
  # The db:prepare script is the last ExecStartPre of each web unit.
  prepare = name: lib.last svc.${name}.serviceConfig.ExecStartPre;
  survivesDockerFailure = import ./survives-docker-failure.nix { inherit lib; };
  checks = {
    "every unit survives a failed Docker start at boot" =
      lib.all (name: survivesDockerFailure svc.${name})
        (
          lib.concatMap
            (
              instance:
              map (unit: "${instance}-${unit}") [
                "network"
                "redis"
                "db"
                "web"
                "worker"
              ]
            )
            [
              "weave"
              "weave-staging"
            ]
        );
    "ldap secret is a real file" = !ldap.symlink;
    "ldap secret is in its own directory" = ldap.path == "/run/weave-ad/bind-password";
    "ldap secret is root-only" = ldap.mode == "400";
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
in
assert lib.assertMsg (failed == [ ]) "weave-alastor: ${lib.concatStringsSep ", " failed}";
pkgs.runCommand "weave-alastor" { } ''
  # `! grep` does not stop a `set -e` script, so check absence like this.
  absent() {
    if grep -F -- "$1" "$2"; then
      echo "unexpected '$1' in $2" >&2
      exit 1
    fi
  }

  # Production: web and worker get the AD settings.
  for f in ${svc.weave-web.serviceConfig.ExecStart} ${svc.weave-worker.serviceConfig.ExecStart}; do
    grep -F -- "--add-host loom.patchwork.internal:100.75.125.1 " $f
    grep -F -- "--add-host spindle.patchwork.internal:100.108.7.59 " $f
    grep -F -- "--volume /run/weave-ad:/run/weave/ad:ro " $f
    grep -F -- '-patchwork.internal-ca-chain.pem:/run/weave/ad-ca.pem:ro' $f
    grep -F -- "--env 'AD_ENABLED=true'" $f
    grep -F -- "--env 'AD_BIND_PASSWORD_FILE=/run/weave/ad/bind-password'" $f
    grep -F -- "--env 'AD_CA_FILE=/run/weave/ad-ca.pem'" $f
    grep -F -- "--env 'AD_BIND_DN=CN=svc-weave-ldap,OU=Service-Accounts,OU=Patchwork,DC=patchwork,DC=internal'" $f
  done

  # AD needs the shared attempt store. Weave refuses to use AD without it.
  for f in ${svc.weave-web.serviceConfig.ExecStart} ${svc.weave-worker.serviceConfig.ExecStart}; do
    grep -F -- '--env REDIS_CACHE_URL=redis://weave-redis:6379/1 ' $f
  done

  # db:prepare does not talk to AD: no mounts, so no bind password. The
  # start of Weave then does not depend on a DC, and email links and
  # passkeys work when both DCs are down.
  absent '--volume' ${prepare "weave-web"}
  absent '--add-host' ${prepare "weave-web"}

  # Staging: none of it. The password of svc-weave-ldap must not reach it.
  for f in ${prepare "weave-staging-web"} ${svc.weave-staging-web.serviceConfig.ExecStart} ${svc.weave-staging-worker.serviceConfig.ExecStart}; do
    absent '--add-host' $f
    absent '/run/weave/' $f
    absent '/run/weave-ad' $f
    absent 'AD_' $f
  done

  # The chain in the store is the forest chain: issuing CA and root.
  chain=$(grep -o -- '/nix/store/[^:]*-patchwork.internal-ca-chain.pem' ${svc.weave-web.serviceConfig.ExecStart} | head -1)
  grep -F 'CN=Patchwork-Issuing-CA' "$chain"
  grep -F 'CN=Patchwork-Root-CA' "$chain"
  test "$(grep -c 'BEGIN CERTIFICATE' "$chain")" -eq 2

  # Staging has the database roles (step 1): weave_app, and the superuser
  # keeps its password.
  grep -F -- 'db_roles weave_audit' ${prepare "weave-staging-web"}
  grep -F -- '-v lock_superuser=false' ${prepare "weave-staging-web"}
  for f in ${prepare "weave-staging-web"} ${svc.weave-staging-web.serviceConfig.ExecStart} ${svc.weave-staging-worker.serviceConfig.ExecStart}; do
    grep -F -- '--env POSTGRES_USER=weave_app ' $f
  done

  # Production has no database roles yet: still the superuser.
  for f in ${prepare "weave-web"} ${svc.weave-web.serviceConfig.ExecStart} ${svc.weave-worker.serviceConfig.ExecStart}; do
    absent 'db_roles' $f
    grep -F -- '--env POSTGRES_USER=weave ' $f
  done
  touch $out
''
