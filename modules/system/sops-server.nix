{ inputs, ... }:
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/secrets/server.yaml";

    secrets = {
      dt_password.neededForUsers = true;
      nb_server_setup_key = { };
    };
  };
}
