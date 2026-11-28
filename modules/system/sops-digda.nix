{ inputs, ... }:
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/digda.yaml";

    secrets = {
      keeper_password.neededForUsers = true;
    };
  };
}
