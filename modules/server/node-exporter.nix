{ lib, config, ... }:
let
  cfg = config.server.nodeExporter;
  inherit (lib)
    mkIf
    mkEnableOption
    mkOption
    types
    ;
in
{
  # Node exporter on the NetBird IP, scraped by the observability stack's Prometheus: on its own host directly,
  # from other hosts through server.observability.prometheus.nodeTargets.
  options.server.nodeExporter = {
    enable = mkEnableOption "node exporter, scraped by Prometheus over NetBird";

    listenAddress = mkOption {
      type = types.str;
      description = "Address to listen on: the host's NetBird IP.";
    };

    port = mkOption {
      type = types.port;
      default = 9100;
    };
  };

  config = mkIf cfg.enable {
    services.prometheus.exporters.node = {
      enable = true;
      enabledCollectors = [ "systemd" ];
      inherit (cfg) listenAddress port;
    };

    # NetBird only; a NetBird access policy limits it to machoke
    networking.firewall.interfaces.${config.services.netbird.clients.wt0.interface}.allowedTCPPorts = [
      cfg.port
    ];
  };
}
