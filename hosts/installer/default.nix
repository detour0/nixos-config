# Install stick for new hosts: the minimal NixOS ISO with sshd on and our public keys, so
# nixos-anywhere can reach it from shaundi with nothing typed on the new machine. Public data only.
# Build: nix build .#nixosConfigurations.installer.config.system.build.isoImage
{
  inputs,
  lib,
  modulesPath,
  ...
}:
let
  inherit (inputs.nix-secrets) server users;
in
{
  imports = [ (modulesPath + "/installer/cd-dvd/installation-cd-minimal.nix") ];

  networking.hostName = "installer";

  # The ISO enables sshd but keeps it from starting at boot
  systemd.services.sshd.wantedBy = lib.mkForce [ "multi-user.target" ];
  services.openssh.settings.PasswordAuthentication = false;

  # nixos-anywhere logs in as root
  users.users.root.openssh.authorizedKeys.keys = [
    users.dt.sshPub
    server.deployPub
  ];
  users.users.nixos.openssh.authorizedKeys.keys = [ users.dt.sshPub ];

  # The login screen shows the address to ssh to
  services.getty.helpLine = lib.mkAfter ''

    IPv4: \4
  '';
}
