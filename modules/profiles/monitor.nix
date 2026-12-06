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
    ../server/observability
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
      # Off on a host whose Grafana reads another host's stack (server.grafana.observabilityUrl)
      observability.enable = lib.mkDefault true;
      alloy.enable = true;
    };
  };
}
