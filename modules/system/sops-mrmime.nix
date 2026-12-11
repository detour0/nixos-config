{ inputs, ... }:
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/secrets/mrmime.yaml";

    # No netbird setup key: one-off keys, joined by hand (netbird-wt0 up --setup-key ...)
    secrets.dt_password.neededForUsers = true;
  };
}
