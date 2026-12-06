# Log gateway (Alloy): the only way into Loki. One secret filter for every stream, so Loki and its readers see only
# aliases of secrets.
{
  lib,
  config,
  ...
}:
let
  obs = config.server.observability;
  cfg = obs.logGateway;
  # Gitleaks' default rules (shapes of known token types) plus generic assignments and auth headers
  secretRules = ./secretfilter.toml;
in
{
  options.server.observability.logGateway.port = lib.mkOption {
    type = lib.types.port;
    default = 3101;
    description = "Push port of the log gateway on 127.0.0.1.";
  };

  config = lib.mkIf obs.enable {
    # The gateway: one secret filter for every stream, so Loki and its readers (Grafana, agents) see only aliases.
    # 127.0.0.1 only: collectors on other hosts push through the proxy (proxy.nix) with the write token.
    services.alloy.enable = true;
    # The WAL below is experimental in Alloy 1.22; the collector (server.alloy) sets this flag when it runs
    services.alloy.extraFlags = lib.mkIf (!(config.server.alloy.enable or false)) [
      "--stability.level=experimental"
    ];
    environment.etc."alloy/gateway.alloy".text = ''
      loki.source.api "gateway" {
        http {
          listen_address = "127.0.0.1"
          listen_port    = ${toString cfg.port}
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
          url = "http://127.0.0.1:${toString obs.loki.port}/loki/api/v1/push"
        }
        // Queue on disk (already redacted), so a Loki restart doesn't drop what is in flight. Experimental in 1.22.
        wal {
          enabled = true
        }
      }
    '';
  };
}
