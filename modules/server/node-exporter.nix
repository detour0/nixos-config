{ lib, config, ... }:
let
  cfg = config.server.nodeExporter;
  inherit (lib)
    mkIf
    mkDefault
    mkEnableOption
    mkOption
    types
    ;
in
{
  # Node exporter for a host without its own Prometheus: the Prometheus on schiggi scrapes it over NetBird
  # (server.prometheus.nodeTargets).
  options.server.nodeExporter = {
    enable = mkEnableOption "node exporter, scraped from another host over NetBird";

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

    # The NetBird IP exists only once the NetBird interface is up; let the exporter bind to it before that.
    boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = mkDefault 1;

    # NetBird only; a NetBird access policy limits it to schiggi
    networking.firewall.interfaces.${config.services.netbird.clients.wt0.interface}.allowedTCPPorts = [
      cfg.port
    ];
  };
}
