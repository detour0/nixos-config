{ inputs, ... }:
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/secrets/digda.yaml";

    secrets = {
      keeper_password.neededForUsers = true;
    };
  };
}
