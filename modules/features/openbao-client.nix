{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.features.openbaoClient;
  bao = inputs.nix-secrets.openbao;
in
{
  # The bao CLI, pointed at the OpenBao on mrmime (server.openbao) with its self-signed cert pinned.
  options.features.openbaoClient = {
    enable = mkEnableOption "bao CLI with BAO_ADDR and BAO_CACERT for the OpenBao on mrmime";

    address = mkOption {
      type = types.str;
      default = bao.addr;
      defaultText = "inputs.nix-secrets.openbao.addr";
    };

    caFile = mkOption {
      type = types.path;
      readOnly = true;
      default = pkgs.writeText "openbao.crt" bao.tlsCert;
      description = "The server's self-signed cert (nix-secrets openbao.tlsCert), public.";
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [ pkgs.openbao ];
    environment.variables = {
      BAO_ADDR = cfg.address;
      BAO_CACERT = "${cfg.caFile}";
    };
  };
}
