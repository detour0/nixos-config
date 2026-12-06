{
  lib,
  config,
  ...
}:
let
  cfg = config.server.loki;
  # Gitleaks' default rules (shapes of known token types) plus generic assignments and auth headers
  secretRules = ./secretfilter.toml;
  inherit (lib)
    mkIf
    mkEnableOption
    mkOption
    types
    ;
in
{
  options.server.loki = {
    enable = mkEnableOption "Loki log store with its gateway (Alloy): collectors push there, never to Loki";

    listenAddress = mkOption {
      type = types.str;
      default = "127.0.0.1";
      description = "Address to listen on.";
    };

    port = mkOption {
      type = types.port;
      default = 3100;
      description = "Port to listen on.";
    };

    gatewayPort = mkOption {
      type = types.port;
      default = 3101;
      description = "Push port of the gateway (127.0.0.1), the only way into Loki.";
    };
  };

  config = mkIf cfg.enable {
    # The gateway: one secret filter for every stream, so Loki and its readers (Grafana, agents) see only aliases.
    # shortcut: listens on 127.0.0.1 only; for collectors on other hosts, listen on NetBird and allow just their IPs.
    services.alloy.enable = true;
    # The WAL below is experimental in Alloy 1.22; the collector (server.alloy) sets this flag when it runs
    services.alloy.extraFlags = lib.mkIf (!config.server.alloy.enable) [
      "--stability.level=experimental"
    ];
    environment.etc."alloy/gateway.alloy".text = ''
      loki.source.api "gateway" {
        http {
          listen_address = "127.0.0.1"
          listen_port    = ${toString cfg.gatewayPort}
        }
        // Keep the collectors' timestamps (e.g. a CI line's own time), not the time of arrival
        use_incoming_timestamp = true
        forward_to = [loki.secretfilter.gateway.receiver]
      }

      // The same secret always gets the same alias: <rule:sha1 of the secret>
      loki.secretfilter "gateway" {
        gitleaks_config = "${secretRules}"
        redact_with     = "<$SECRET_NAME:$SECRET_HASH>"
        forward_to      = [loki.write.loki.receiver]
      }

      loki.write "loki" {
        endpoint {
          url = "http://${cfg.listenAddress}:${toString cfg.port}/loki/api/v1/push"
        }
        // Queue on disk (already redacted), so a Loki restart doesn't drop what is in flight. Experimental in 1.22.
        wal {
          enabled = true
        }
      }
    '';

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
          # Else guessed from eth0/en0, which schiggi doesn't have
          instance_addr = "127.0.0.1";
        };

        server = {
          http_listen_address = cfg.listenAddress;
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

        limits_config = {
          reject_old_samples = true;
          reject_old_samples_max_age = "168h";
          retention_period = "8640h"; # 360 days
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
