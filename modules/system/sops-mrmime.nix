{ inputs, ... }:
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/mrmime.yaml";

    secrets = {
      dt_password.neededForUsers = true;
      nb_setup_key = { };
    };
  };
}
