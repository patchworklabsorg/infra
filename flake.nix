{
  description = "Patchwork Labs declarative infra: hosts, shared NixOS modules and secrets";

  # This repo is public and must stay buildable by every org admin, so it never
  # takes jaspermayone/infra (private) as an input. The dependency goes the
  # other way: jaspermayone/infra imports nixosModules from here for alastor.
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";

    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.darwin.follows = "";
      inputs.home-manager.follows = "";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      agenix,
      disko,
      deploy-rs,
      ...
    }:
    let
      tailnet = "wildebeest-stargazer.ts.net";

      # Lab VMs on pve01, VLAN 90. See README for the address plan.
      hosts = [
        "warp" # misc: redirects and other low-risk shared things
        "batting" # Quilt
        "weft" # Krater
        "hank" # Stash
        "twill" # Selvage
        "skein" # patchwork_central, prod
        "seam" # patchwork_central_restricted, prod
        "hem" # both staging clusters
      ];

      mkHost =
        name:
        nixpkgs.lib.nixosSystem {
          modules = [
            agenix.nixosModules.default
            disko.nixosModules.disko
            # On by default for the lab hosts. Not in nixosModules, so alastor
            # does not get it.
            ./modules/banner
            ./hosts/${name}/configuration.nix
            # modules/auto-upgrade compares this with the head of main. A
            # deploy from a dirty tree gets "<sha>-dirty", so the next run
            # switches the host back to main.
            { system.configurationRevision = self.rev or self.dirtyRev or null; }
          ];
        };

      # deploy-rs's helpers with the deploy-rs program of nixpkgs, which comes
      # from cache.nixos.org. The program of the flake is compiled from source
      # in every CI run.
      deployLib = nixpkgs.lib.genAttrs (builtins.attrNames deploy-rs.lib) (
        system:
        (import nixpkgs {
          inherit system;
          overlays = [
            deploy-rs.overlays.default
            (_final: prev: {
              deploy-rs = {
                inherit (nixpkgs.legacyPackages.${system}) deploy-rs;
                inherit (prev.deploy-rs) lib;
              };
            })
          ];
        }).deploy-rs.lib
      );
    in
    {
      nixosModules = {
        # The Weave service module alone, with no instance settings.
        weave = ./modules/weave;
        # Weave on alastor: instance settings, deploy key, Traefik routes and
        # agenix secrets. Weave stays on alastor.
        weave-alastor = ./hosts/alastor/weave.nix;
        # alastor as the public edge for apps on the lab app VMs. Import it
        # next to weave-alastor.
        edge-alastor = ./hosts/alastor/edge.nix;
        # The Quilt service module alone, with no instance settings.
        quilt = ./modules/quilt;
        # The Krater service module alone, with no instance settings. weft
        # imports it through hosts/weft/krater.nix.
        krater = ./modules/krater;
        # The Stash service module alone, with no instance settings. hank
        # imports it through hosts/hank/stash.nix.
        stash = ./modules/stash;
        # The Selvage service module alone, with no instance settings. twill
        # imports it through hosts/twill/selvage.nix.
        selvage = ./modules/selvage;
      };

      nixosConfigurations = nixpkgs.lib.genAttrs hosts mkHost;

      # deploy .#<host>. Over the tailnet, as on jaspermayone/infra's lab hosts.
      # Activation restarts sshd and tailscaled, which cuts the connection
      # deploy-rs confirms over, so magic rollback would always time out.
      # Port 2222 is sshd, not Tailscale SSH (modules/common): the session must
      # live outside tailscaled. The first deploy of a host that does not have
      # 2222 yet needs `--ssh-opts "-p 22"`.
      deploy.nodes = nixpkgs.lib.genAttrs hosts (name: {
        hostname = "${name}.${tailnet}";
        sshOpts = [
          "-p"
          "2222"
        ];
        magicRollback = false;
        autoRollback = false;
        profiles.system = {
          sshUser = "jsp";
          user = "root";
          path = deployLib.x86_64-linux.activate.nixos self.nixosConfigurations.${name};
        };
      });

      checks =
        nixpkgs.lib.recursiveUpdate
          # deploy-rs's own checks, deploy-schema-<host> and deploy-activate-<host>.
          # Both build the whole system of each host they are for, so there is one
          # of each for each host: CI builds them on several machines.
          (builtins.mapAttrs (
            _: lib:
            nixpkgs.lib.concatMapAttrs (
              host: node:
              nixpkgs.lib.mapAttrs' (check: value: {
                name = "${check}-${host}";
                inherit value;
              }) (lib.deployChecks (self.deploy // { nodes.${host} = node; }))
            ) self.deploy.nodes
          ) deployLib)
          (
            nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (
              system:
              let
                pkgs = nixpkgs.legacyPackages.${system};
              in
              {
                ad-org = import ./tests/ad-org.nix {
                  inherit pkgs;
                  hosts = builtins.attrNames self.nixosConfigurations;
                };
                local-ad-names = import ./tests/local-ad-names.nix {
                  inherit pkgs;
                  hosts = self.nixosConfigurations;
                };
                boot-resilience = import ./tests/boot-resilience.nix {
                  inherit pkgs;
                  hosts = self.nixosConfigurations;
                };
                # Format check for every Terraform root. OpenTofu replaces
                # Terraform because Terraform is unfree. The format is the same.
                terraform-fmt =
                  pkgs.runCommand "terraform-fmt"
                    {
                      nativeBuildInputs = [ pkgs.opentofu ];
                      src = ./terraform;
                    }
                    ''
                      tofu fmt -check -recursive -diff $src
                      touch $out
                    '';
                # modules/weave database roles on a real PostgreSQL 17.
                weave-db-roles = import ./tests/weave-db-roles.nix { inherit pkgs; };
                # ansible/filter_plugins (vyos_split_secrets for thimble) and vyos.yml.
                ansible-filters =
                  pkgs.runCommand "ansible-filters"
                    {
                      nativeBuildInputs = [
                        (pkgs.python3.withPackages (p: [
                          p.jinja2
                          p.pyyaml
                        ]))
                      ];
                      src = ./ansible;
                    }
                    ''
                      cd $src
                      python3 -m unittest discover -s tests -v
                      touch $out
                    '';
              }
              // nixpkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
                central-db = import ./tests/central-db.nix { inherit pkgs; };
                emojibot = import ./tests/emojibot.nix { inherit pkgs; };
                partner-busy = import ./tests/partner-busy.nix { inherit pkgs; };
                ad-join = import ./tests/ad-join.nix {
                  inherit pkgs;
                  hosts = self.nixosConfigurations;
                };
                ad-join-outage = import ./tests/ad-join-outage.nix { inherit pkgs; };
                banner = import ./tests/banner.nix {
                  inherit pkgs;
                  inherit (nixpkgs.lib) nixosSystem;
                  hosts = self.nixosConfigurations;
                  inherit (self) nixosModules;
                  agenixModule = agenix.nixosModules.default;
                };
                quilt-batting = import ./tests/quilt-batting.nix {
                  inherit pkgs;
                  inherit (nixpkgs.lib) nixosSystem;
                  module = ./hosts/batting/quilt.nix;
                  agenixModule = agenix.nixosModules.default;
                };
                weave-alastor = import ./tests/weave-alastor.nix {
                  inherit pkgs;
                  inherit (nixpkgs.lib) nixosSystem;
                  module = self.nixosModules.weave-alastor;
                  agenixModule = agenix.nixosModules.default;
                };
              }
              # weft is an x86_64-linux host, so its check builds there.
              // nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
                krater-weft = import ./tests/krater-weft.nix {
                  inherit pkgs;
                  inherit (nixpkgs.lib) nixosSystem;
                  weft = self.nixosConfigurations.weft;
                  inherit (self.nixosConfigurations) skein hem hank;
                  edgeModule = self.nixosModules.edge-alastor;
                };
              }
            )
          );

      devShells = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShell {
            packages = [
              pkgs.opentofu
              pkgs.google-cloud-sdk
              # agenix -e / -r.
              agenix.packages.${system}.default
              pkgs.openssl
              # Most bin/new-*-secrets scripts encrypt with age itself.
              pkgs.age
            ];
          };
        }
      );

      # The installer ISO for new VMs: root takes the admin keys, so
      # nixos-anywhere connects without a console login.
      # nix build .#installer-iso -o result-installer
      packages.x86_64-linux.installer-iso =
        (nixpkgs.lib.nixosSystem { modules = [ ./hosts/installer.nix ]; }).config.system.build.isoImage;

      formatter.x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt-tree;
      formatter.aarch64-linux = nixpkgs.legacyPackages.aarch64-linux.nixfmt-tree;
      formatter.aarch64-darwin = nixpkgs.legacyPackages.aarch64-darwin.nixfmt-tree;
    };
}
