{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib)
    attrNames
    genAttrs
    mkOption
    types
    ;
  # Binary caches a host may trust besides cache.nixos.org (machine.binaryCaches)
  caches = {
    devenv = {
      url = "https://devenv.cachix.org";
      key = "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw=";
    };
    nix-community = {
      url = "https://nix-community.cachix.org";
      key = "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=";
    };
    nixpkgs-python = {
      url = "https://nixpkgs-python.cachix.org";
      key = "nixpkgs-python.cachix.org-1:hxjI7pFxTyuTHn2NkvWCrAUcNZLNS3ZAvfYNuYifcEU=";
    };
  };
  trusted = map (name: caches.${name}) config.machine.binaryCaches;
in
{
  imports = [
    inputs.sops-nix.nixosModules.sops
    ../../lib/user-manager.nix
    ./boot.nix
    ./bootstrap.nix
    ./fonts.nix
    ./gc.nix
  ];

  options.machine = {
    type = mkOption {
      type = types.enum [
        "client"
        "headless"
      ];
      description = "client = graphical session (fonts, X); headless = server.";
    };

    bootloader = {
      type = mkOption {
        type = types.enum [
          "dedicated"
          "vServer"
        ];
        description = ''
          dedicated:  UEFI machine, systemd-boot
          vServer:    BIOS VPS, GRUB on a GPT disk (needs an EF02 partition)
        '';
      };

      configurationLimit = mkOption {
        type = types.ints.positive;
        default = 5;
        description = "How many generations to keep in the boot menu.";
      };
    };

    binaryCaches = mkOption {
      type = types.listOf (types.enum (attrNames caches));
      default = [ ];
      description = ''
        Binary caches this host trusts besides cache.nixos.org. A trusted cache can supply any store path the
        host fetches, so list only what the host builds from (profile.dev adds devenv's).
      '';
    };
  };

  config = {
    nixpkgs.config.allowUnfree = true;
    networking.firewall.checkReversePath = "strict"; # NixOS 26.11 default is "loose"

    nix.settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      extra-substituters = map (c: c.url) trusted;
      extra-trusted-public-keys = map (c: c.key) trusted;
      # 500 MiB
      download-buffer-size = 524288000;
    };
    # Flakes only: <nixpkgs> resolves through the flake registry, no root channels
    nix.channel.enable = false;

    # Every role decrypts with the host's SSH key; the role module (sops-*.nix) picks the file and the secrets
    sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

    time.timeZone = "Europe/Berlin";

    # English UI, German formats
    i18n.defaultLocale = "en_US.UTF-8";
    i18n.extraLocaleSettings = genAttrs [
      "LC_ADDRESS"
      "LC_IDENTIFICATION"
      "LC_MEASUREMENT"
      "LC_MONETARY"
      "LC_NAME"
      "LC_NUMERIC"
      "LC_PAPER"
      "LC_TELEPHONE"
      "LC_TIME"
    ] (_: "de_DE.UTF-8");

    services.xserver.xkb = {
      layout = "us,de";
      variant = "altgr-intl,";
    };

    # No ~2 s pause after a wrong sudo password; sudo still allows 3 tries per run.
    # Guessing via sudo needs a shell as the user already, and yescrypt hashing keeps it slow.
    security.pam.services.sudo.nodelay = true;
  };
}
