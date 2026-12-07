{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib)
    elem
    mkEnableOption
    mkIf
    mkOption
    optional
    optionals
    types
    ;
  cfg = config.features.container;
  docker = elem cfg.runtime [
    "docker"
    "both"
  ];
  podman = elem cfg.runtime [
    "podman"
    "both"
  ];
  # Docker reads DNS from /etc/resolv.conf, which containers cannot use on NixOS (resolved's stub on 127.0.0.53)
  dns = config.networking.nameservers;
  # Rootful Docker with resolved: containers ask the host's resolved through an extra stub listener on the default
  # bridge, so they resolve what the host resolves (NetBird zones like fflaig.internal included), not only public names.
  hostDns = docker && !cfg.rootless && config.services.resolved.enable;
  # Docker's default bridge network, pinned below (bip); the stub listens on its gateway address
  bridge = "172.17.0.1/16";
  bridgeIp = lib.head (lib.splitString "/" bridge);
in
{
  options.features.container = {
    enable = mkEnableOption "container runtimes";

    runtime = mkOption {
      type = types.enum [
        "docker"
        "podman"
        "both"
      ];
      default = "docker";
      description = "Container runtime to enable";
    };

    compose = mkOption {
      type = types.bool;
      default = true;
      description = "Include docker-compose/podman-compose";
    };

    rootless = mkOption {
      type = types.bool;
      default = true;
      description = "Run docker in rootless mode";
    };
  };

  config = mkIf cfg.enable {
    virtualisation.docker = mkIf docker {
      enable = !cfg.rootless;

      rootless = mkIf cfg.rootless {
        enable = true;
        setSocketVariable = true;
        daemon.settings = { inherit dns; };
      };

      daemon.settings = mkIf (!cfg.rootless) {
        dns = if hostDns then [ bridgeIp ] else dns;
        bip = mkIf hostDns bridge;
        log-driver = "json-file";
        log-opts = {
          max-size = "300m";
          max-file = "5";
        };
      };
    };

    # The stub binds before docker0 exists (resolved uses IP_FREEBIND for extra listeners). Containers on compose
    # networks (br-*) ask from their own address too: Docker's embedded DNS (127.0.0.11) forwards from the container.
    services.resolved.settings.Resolve.DNSStubListenerExtra = mkIf hostDns bridgeIp;
    networking.firewall.interfaces = mkIf hostDns (
      lib.genAttrs [ "docker0" "br-+" ] (_: {
        allowedUDPPorts = [ 53 ];
        allowedTCPPorts = [ 53 ];
      })
    );

    virtualisation.podman = mkIf podman {
      enable = true;
      dockerCompat = cfg.runtime == "both";
      defaultNetwork.settings.dns_enabled = true;
    };

    environment.systemPackages = optionals cfg.compose (
      optional docker pkgs.docker-compose
      ++ optional podman pkgs.podman-compose
      ++ optional docker pkgs.lazydocker
    );
  };
}
