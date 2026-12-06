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
    ../../modules/system/sops-machoke.nix
    ../../modules/profiles
    ../../modules/server/node-exporter.nix
    ../../users/dt.nix
  ];

  networking.hostName = "machoke";

  machine = {
    type = "headless";
    bootloader.type = "dedicated";
  };

  # Data drive (sda1), kept out of disko (disk-config.nix): plugged in after the install, never formatted.
  # nofail: boot goes on without it instead of stopping in emergency mode.
  fileSystems."/storage" = {
    device = "/dev/disk/by-uuid/7afc0379-6ca9-4174-b38e-db5b8310cc97";
    fsType = "ext4";
    options = [ "nofail" ];
  };

  # Swap file instead of a partition: resizable without repartitioning. NixOS creates it at boot.
  # Overflow only (32 GB RAM, no hibernation): more mostly drags out thrashing before the OOM killer acts.
  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 16 * 1024; # MiB
    }
  ];

  services.journald.settings.Journal.Storage = "persistent";

  features.netbird.enable = true;

  # Metrics for the Prometheus on schiggi
  server.nodeExporter = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.machoke.netbirdIp;
  };

  # Only the keys declared here log in (root: deploy, dt: dt); ~/.ssh/authorized_keys is ignored
  services.openssh.authorizedKeysInHomedir = false;

  # Only root (deploy-rs) and admins talk to the nix daemon; no service or other user can.
  # wheel is needed: home-manager activates as dt and uses the daemon. dt has sudo anyway.
  nix.settings.allowed-users = [
    "root"
    "@wheel"
  ];

  profile.core = {
    enable = true;
    users = [ dt.name ];
    ssh = {
      state = "server";
      rootKeyPub = inputs.nix-secrets.server.deployPub;
      userKeyPub = inputs.nix-secrets.users.dt.sshPub;
    };
  };

  # Claude Code's agent key, as dt only (never root): dt has sudo with password only
  users.users.${dt.name}.openssh.authorizedKeys.keys = [ inputs.nix-secrets.agents.claude.sshPub ];

  # Do not change from 26.05!
  system.stateVersion = "26.05";
}
