{ config, inputs, ... }:
let
  inherit (config.myUsers) dt;
in
{
  imports = [
    inputs.disko.nixosModules.disko
    ./hardware-configuration.nix
    ./disk-config.nix
    ../../modules/system
    ../../modules/system/sops-mrmime.nix
    ../../modules/profiles
    ../../modules/server/node-exporter.nix
    ../../modules/server/openbao.nix
    ../../users/dt.nix
  ];

  networking.hostName = "mrmime";

  machine = {
    type = "headless";
    bootloader.type = "dedicated";
  };

  services.journald.settings.Journal.Storage = "persistent";

  # Only root (deploy-rs) and admins talk to the nix daemon; no service or other user can.
  # wheel is needed: home-manager activates as dt and uses the daemon. dt has sudo anyway.
  nix.settings.allowed-users = [
    "root"
    "@wheel"
  ];

  features.netbird.enable = true;

  # Services that listen on the NetBird IP bind it before nb-wt0 is up (node exporter, OpenBao)
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  # Metrics for the Prometheus on schiggi
  server.nodeExporter = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.mrmime.netbirdIp;
  };

  server.openbao = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.mrmime.netbirdIp;
    sealKeyId = "sops-20261205";
  };

  profile.core = {
    enable = true;
    users = [ dt.name ];
    ssh = {
      state = "server";
      rootKeyPub = inputs.nix-secrets.server.deployPub;
      userKeyPub = inputs.nix-secrets.users.dt.sshPub;
    };
  };

  # Do not change from 26.05!
  system.stateVersion = "26.05";
}
