# Prometheus on 127.0.0.1: scrapes this host's node exporter (server.nodeExporter) and nodeTargets, the
# cAdvisors (server.cadvisor) in cadvisorTargets, this host's Postgres exporter (server.postgres) and postgresTargets,
# and the CrowdSec bouncers in crowdsecTargets. Read locally or
# through the proxy (proxy.nix); nothing writes into it.
{
  lib,
  config,
  ...
}:
let
  obs = config.server.observability;
  cfg = obs.prometheus;
  ne = config.server.nodeExporter;
  pgx = config.services.prometheus.exporters.postgres;
  job =
    name: targets:
    lib.optional (targets != [ ]) {
      job_name = name;
      static_configs = [ { inherit targets; } ];
    };
  inherit (lib) mkOption types;
in
{
  options.server.observability.prometheus = {
    port = mkOption {
      type = types.port;
      default = 9090;
      description = "Port of Prometheus on 127.0.0.1.";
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

    cadvisorTargets = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "<netbird-ip>:9338" ];
      description = "cAdvisors (server.cadvisor) to scrape, job cadvisor.";
    };

    postgresTargets = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "<netbird-ip>:9187" ];
      description = "Postgres exporters on other hosts (server.postgres.exporterAddress), scraped in the same job as the local one (postgres-db).";
    };

    crowdsecTargets = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "<netbird-ip>:60601" ];
      description = "CrowdSec firewall bouncers (modules/system/crowdsec-firewall-bouncer.nix) to scrape, job crowdsec-bouncer.";
    };
  };

  config = lib.mkIf obs.enable {
    services.prometheus = {
      enable = true;
      listenAddress = "127.0.0.1";
      inherit (cfg) retentionTime port;

      scrapeConfigs = [
        {
          # Basic scrape config for Prometheus to scrape itself (health check)
          job_name = "prometheus";
          static_configs = [ { targets = [ "localhost:${toString cfg.port}" ]; } ];
        }
        {
          job_name = "node-machine-wide";
          static_configs = [
            {
              targets =
                lib.optional (ne.enable or false) "${ne.listenAddress}:${toString ne.port}" ++ cfg.nodeTargets;
            }
          ];
        }
      ]
      ++ job "cadvisor" cfg.cadvisorTargets
      ++ job "postgres-db" (
        lib.optional pgx.enable "${pgx.listenAddress}:${toString pgx.port}" ++ cfg.postgresTargets
      )
      ++ job "crowdsec-bouncer" cfg.crowdsecTargets;
    };
  };
}
