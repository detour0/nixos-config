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

    # The NetBird IP exists only once the NetBird interface is up; the host must let the exporter bind to it
    # before that. Set by the host, not here: it's host-wide and other services rely on it too.
    assertions = [
      {
        assertion = toString (config.boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" or 0) == "1";
        message = "server.nodeExporter listens on ${cfg.listenAddress} (NetBird), which may not exist yet at boot: set boot.kernel.sysctl.\"net.ipv4.ip_nonlocal_bind\" = 1 in this host's config.";
      }
    ];

    # NetBird only; a NetBird access policy limits it to schiggi
    networking.firewall.interfaces.${config.services.netbird.clients.wt0.interface}.allowedTCPPorts = [
      cfg.port
    ];
  };
}
