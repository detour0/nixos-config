{ inputs, ... }:
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/machoke.yaml";

    secrets.dt_password.neededForUsers = true;
  };
}
