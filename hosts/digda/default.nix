{ config, inputs, ... }:
let
  inherit (config.myUsers) keeper;
in
{
  imports = [
    inputs.disko.nixosModules.disko
    ./hardware-configuration.nix
    ./disk-config.nix
    ../../modules/system
    ../../modules/system/sops-digda.nix
    ../../modules/system/crowdsec-firewall-bouncer.nix
    ../../modules/server/node-exporter.nix
    ../../modules/profiles
    ../../users/keeper.nix
  ];

  networking.hostName = "digda";

  machine = {
    type = "headless";
    binaryCaches = [ ]; # no devenv here, so no cache beyond cache.nixos.org (profile.dev would add devenv's)
    bootloader.type = "vServer";
  };

  services.journald.settings.Journal.Storage = "persistent";

  # The QXL virtual GPU hung on 2026-11-20 (fence never signalled, PID 1 stuck writing
  # to the console), so the reboot stalled. Headless: the plain framebuffer is enough.
  boot.blacklistedKernelModules = [ "qxl" ];

  # Pangolin with Newt
  networking.firewall = {
    allowedTCPPorts = [
      80
      443
    ];
    allowedUDPPorts = [
      21820
      51820
    ];
  };

  features.netbird.enable = true;

  # Services that listen on the NetBird IP bind it before nb-wt0 is up (node exporter)
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  # Metrics for the Prometheus on schiggi
  server.nodeExporter = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.digda.netbirdIp;
  };

  profile = {
    core = {
      enable = true;
      users = [ keeper.name ];
      ssh = {
        state = "server";
        rootKeyPub = inputs.nix-secrets.server.deployPub;
        userKeyPub = inputs.nix-secrets.users.dt.sshPub;
      };
    };

    dev = {
      enable = true;
      users = [ keeper.name ];
      containers = {
        enable = true;
        runtime = "docker";
        dockerRootless = false;
      };
    };
  };

  # Do not change from 26.05!
  system.stateVersion = "26.05";
}
