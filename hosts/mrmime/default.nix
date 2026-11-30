{
  config,
  inputs,
  lib,
  ...
}:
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
    ../../users/dt.nix
  ];

  networking.hostName = "mrmime";

  machine = {
    type = "headless";
    bootloader.type = "dedicated";
  };

  services.journald.storage = "persistent";

  # sshd on every interface until the host runs well on netbird; core keeps it on netbird only. Remove later.
  services.openssh.openFirewall = lib.mkForce true;

  # Only root (deploy-rs) talks to the nix daemon
  nix.settings.allowed-users = [ "root" ];

  features.netbird = {
    enable = true;
    setupKeyFile = config.sops.secrets.nb_setup_key.path;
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
