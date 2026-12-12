{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    # The central git hooks (templates/git-hooks). Bump: nix flake update githooks
    githooks = {
      url = "git+ssh://forgejo/homelab/templates.git?dir=git-hooks";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    # Forgejo only (modules/server/forgejo.nix). Fixed rev: bumped by hand, never by `nix flake update`.
    nixpkgs-forgejo.url = "github:nixos/nixpkgs/3457b69ac4aba6d9ea9a743370af160fb502db29";
    # llama.cpp with CUDA only (modules/server/llm.nix). Fixed rev: no public cache has that build, every new rev
    # compiles it again (hours). Bump it by hand, then build it as described there.
    nixpkgs-llama.url = "github:nixos/nixpkgs/dd3cfcafd3168dacca0c76edcb40f60247041ade";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-secrets = {
      url = "git+ssh://forgejo/homelab/nix-secrets.git";
      inputs.nixpkgs.follows = "nixpkgs"; # only its dev shell uses it
      inputs.githooks.follows = "githooks"; # same
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # The CI runner's VM on machoke (modules/server/forgejo-runner-vm.nix)
    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    firefox-addons = {
      url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Pinned: no public cache has hermes builds, so every new rev builds the desktop app from source.
    # Bump the rev on purpose when you want a new version.
    hermes-agent.url = "github:NousResearch/hermes-agent/231e55958160cbf1ff7b7889b89695ea736614bc";
    # Voice dictation (modules/features/home/voxtype.nix). Pinned to a release tag; bump it on purpose.
    voxtype = {
      url = "github:peteonrails/voxtype/v1.3.1";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    # tmux status bar (modules/features/home/tmux.nix). Follows main: `nix flake update` moves it.
    tmux-powerkit = {
      url = "github:fabioluciano/tmux-powerkit";
      flake = false;
    };
    # smart-splits.nvim's tmux backend, Neovim and tmux halves (pkgs/smart-splits-backend-tmux).
    # Follows main: `nix flake update` moves it.
    smart-splits-backend-tmux = {
      url = "github:smart-splits-nvim/backend-tmux";
      flake = false;
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      deploy-rs,
      githooks,
      ...
    }:
    let
      myLib = nixpkgs.lib.extend (selfLib: superLib: (import ./lib { lib = selfLib; }));
    in
    {
      nixosConfigurations = {

        shaundi = nixpkgs.lib.nixosSystem {
          modules = [
            ./hosts/shaundi
            { nixpkgs.hostPlatform = "x86_64-linux"; }
          ];

          specialArgs = {
            inherit inputs;
            lib = myLib;
            # Do not change from 25-05!
            stateVersionH = "25.05";
          };
        };

        schiggi = nixpkgs.lib.nixosSystem {
          modules = [
            ./hosts/schiggi
            { nixpkgs.hostPlatform = "x86_64-linux"; }
          ];
          specialArgs = {
            inherit inputs;
            lib = myLib;
            # Do not change from 25-11!
            stateVersionH = "25.11";
          };
        };

        digda = nixpkgs.lib.nixosSystem {
          modules = [
            ./hosts/digda
            { nixpkgs.hostPlatform = "x86_64-linux"; }
          ];
          specialArgs = {
            inherit inputs;
            lib = myLib;
            # Do not change from 26.05!
            stateVersionH = "26.05";
          };
        };

        mrmime = nixpkgs.lib.nixosSystem {
          modules = [
            ./hosts/mrmime
            { nixpkgs.hostPlatform = "x86_64-linux"; }
          ];
          specialArgs = {
            inherit inputs;
            lib = myLib;
            # Do not change from 26.05!
            stateVersionH = "26.05";
          };
        };

        machoke = nixpkgs.lib.nixosSystem {
          modules = [
            ./hosts/machoke
            { nixpkgs.hostPlatform = "x86_64-linux"; }
          ];
          specialArgs = {
            inherit inputs;
            lib = myLib;
            # Do not change from 26.05!
            stateVersionH = "26.05";
          };
        };

        # Install stick (hosts/installer), not a machine
        installer = nixpkgs.lib.nixosSystem {
          modules = [
            ./hosts/installer
            { nixpkgs.hostPlatform = "x86_64-linux"; }
          ];
          specialArgs = { inherit inputs; };
        };
      };

      # No ssh prompts while deploy-rs runs hosts in parallel (they would share the terminal and hang):
      # host keys come pinned (modules/system/sops-admin.nix), the key passphrase is asked once by `just d`
      # before deploy starts. An unknown host key or an empty agent fails at once instead of waiting.
      deploy.sshOpts = [
        "-o"
        "BatchMode=yes"
        "-o"
        "StrictHostKeyChecking=yes"
      ];
      deploy.nodes = {
        schiggi = {
          hostname = "schiggi"; # ssh alias (modules/profiles/core.nix): deploy key, cached in the agent
          profiles.system = {
            sshUser = "root";
            remoteBuild = true;
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.schiggi;
          };
        };
        digda = {
          hostname = "digda"; # ssh alias (modules/profiles/core.nix)
          profiles.system = {
            sshUser = "root";
            remoteBuild = false;
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.digda;
          };
        };
        mrmime = {
          hostname = "mrmime"; # ssh alias (modules/profiles/core.nix)
          profiles.system = {
            sshUser = "root";
            remoteBuild = true;
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.mrmime;
          };
        };
        machoke = {
          hostname = "machoke"; # ssh alias (modules/profiles/core.nix)
          profiles.system = {
            sshUser = "root";
            remoteBuild = true;
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.machoke;
          };
        };
      };

      # Tools of the repo hooks (bin/git_hooks); they load this shell themselves.
      devShells.x86_64-linux.default =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        in
        pkgs.mkShell {
          packages = with pkgs; [
            nixfmt
            statix
          ];
          # Points core.hooksPath at the central git hooks (templates/git-hooks): main checkout, through direnv.
          shellHook = "${githooks.packages.x86_64-linux.default}/lib/enable";
        };

      # Slow VM tests, kept out of `checks` so `nix flake check` stays fast: `just test`
      legacyPackages.x86_64-linux.tests.forgejo-bootstrap = import ./tests/forgejo-bootstrap.nix {
        inherit inputs;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      legacyPackages.x86_64-linux.tests.cadvisor = import ./tests/cadvisor.nix {
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      legacyPackages.x86_64-linux.tests.postgres = import ./tests/postgres.nix {
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      legacyPackages.x86_64-linux.tests.gateway = import ./tests/gateway.nix {
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      legacyPackages.x86_64-linux.tests.browser-lab-vm = import ./tests/browser-lab-vm.nix {
        inherit inputs;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      legacyPackages.x86_64-linux.tests.forgejo-runner-vm = import ./tests/forgejo-runner-vm.nix {
        inherit inputs;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      legacyPackages.x86_64-linux.tests.forgejo-runner-remote = import ./tests/forgejo-runner-remote.nix {
        inherit inputs;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };

      checks = builtins.mapAttrs (system: deployLib: deployLib.deployChecks self.deploy) deploy-rs.lib;
    };
}
