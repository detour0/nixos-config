{ config, lib, ... }:

let
  inherit (lib)
    mkIf
    mkOption
    mkProfileOptions
    types
    ;
  cfg = config.profile.monitor;
  localhost = "127.0.0.1";
in
{
  imports = [
    ../server/grafana.nix
    ../server/prometheus.nix
    ../server/loki.nix
    ../server/alloy.nix
  ];

  options.profile.monitor = mkProfileOptions config "Monitor stack graf/prom/loki/alloy" {
    listenAddress = mkOption {
      type = types.str;
      default = localhost;
    };
  };

  config = mkIf cfg.enable {
    server = {
      grafana = {
        enable = true;
        inherit (cfg) listenAddress;
      };
      prometheus.enable = true;
      loki.enable = true;
      alloy.enable = true;
    };
  };
}
