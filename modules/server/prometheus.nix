{
  lib,
  config,
  ...
}:
let
  cfg = config.server.prometheus;
  inherit (lib)
    mkIf
    mkEnableOption
    mkOption
    types
    ;
in
{
  options.server.prometheus = {
    enable = mkEnableOption "Prometheus monitoring server";

    listenAddress = mkOption {
      type = types.str;
      default = "127.0.0.1";
      description = "Address to listen on.";
    };

    port = mkOption {
      type = types.port;
      default = 9090;
      description = "Port to listen on.";
    };

    retentionTime = mkOption {
      type = types.str;
      default = "60d";
      description = "How long to retain metrics.";
    };

    nodeTargets = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "<netbird-ip>:9100" ];
      description = "Node exporters on other hosts (server.nodeExporter), scraped in the same job as the local one.";
    };
  };

  config = mkIf cfg.enable {
    services.prometheus = {
      enable = true;

      extraFlags = [ "--web.enable-remote-write-receiver" ];

      inherit (cfg) retentionTime listenAddress port;

      # Machine metrics exporter
      exporters.node = {
        enable = true;
        enabledCollectors = [
          "systemd"
          "diskstats"
          "filesystem"
          "netdev"
          "meminfo"
          "cpu"
        ];
        inherit (cfg) listenAddress;
        port = 9100;
      };

      scrapeConfigs = [
        {
          # Basic scrape config for Prometheus to scrape itself (health check)
          job_name = "prometheus";
          static_configs = [ { targets = [ "localhost:${toString cfg.port}" ]; } ];
        }
        {
          job_name = "node-machine-wide";
          static_configs = [ { targets = [ "${cfg.listenAddress}:9100" ] ++ cfg.nodeTargets; } ];
        }
      ];
    };
  };
}
