{ inputs, ... }:
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/secrets/machoke.yaml";

    secrets.dt_password.neededForUsers = true;
  };
}
