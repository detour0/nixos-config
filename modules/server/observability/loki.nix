# Loki on 127.0.0.1: written only by the log gateway (log-gateway.nix), read locally or through the proxy (proxy.nix)
{
  lib,
  config,
  ...
}:
let
  obs = config.server.observability;
  cfg = obs.loki;
in
{
  options.server.observability.loki.port = lib.mkOption {
    type = lib.types.port;
    default = 3100;
    description = "Port of Loki on 127.0.0.1.";
  };

  config = lib.mkIf obs.enable {
    services.loki = {
      enable = true;

      configuration = {
        # One tenant: without this, every push needs an X-Scope-OrgID header
        auth_enabled = false;
        # Single node: index/cache directories under path_prefix, ring in memory
        common = {
          path_prefix = "/var/lib/loki";
          replication_factor = 1;
          ring.kvstore.store = "inmemory";
          # Else guessed from eth0/en0, which machoke doesn't have
          instance_addr = "127.0.0.1";
        };

        server = {
          http_listen_address = "127.0.0.1"; # readers come through the proxy (proxy.nix)
          http_listen_port = cfg.port;
          grpc_listen_address = "127.0.0.1"; # Secure gRPC locally
          grpc_listen_port = 9096;
        };

        # Modern schema for better performance
        schema_config = {
          configs = [
            {
              from = "2024-01-01";
              store = "tsdb";
              object_store = "filesystem";
              schema = "v13";
              index = {
                prefix = "index_";
                period = "24h";
              };
            }
          ];
        };

        # Simple filesystem storage (easily migrate to S3 later)
        storage_config = {
          filesystem = {
            directory = "/var/lib/loki/chunks";
          };
        };

        # Grafana's Logs Drilldown: log patterns per stream
        pattern_ingester.enabled = true;

        limits_config = {
          # Logs Drilldown: log volume per label
          volume_enabled = true;
          reject_old_samples = true;
          reject_old_samples_max_age = "168h";
          retention_period = "8640h"; # 360 days
          # No delete API: on 127.0.0.1 it has no auth, so any local user could erase logs (the proxy 403s it anyway)
          deletion_mode = "disabled";
        };

        compactor = {
          working_directory = "/var/lib/loki/compactor";
          delete_request_store = "filesystem";
          retention_enabled = true;
          retention_delete_delay = "2h";
        };
      };
    };
  };
}
