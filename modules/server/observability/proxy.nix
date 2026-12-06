# The stack's only door to the network: nginx on the NetBird IP, with a bearer token per role.
#   write token (collectors, server.alloy): POST /loki/api/v1/push, into the log gateway, never Loki directly
#   read token (Grafana, server.grafana):   Loki's /loki/api/v1/* and Prometheus' /api/v1/* read API
# Everything else (Loki's delete API, Prometheus' write/admin/OTLP API, other paths) is 403.
# Tokens: sops loki_write_token and loki_read_token, rendered into an nginx map at activation, never in the store.
{
  lib,
  config,
  ...
}:
let
  obs = config.server.observability;
  cfg = obs.proxy;
  inherit (lib) mkOption types;
  tokens = "observability-proxy-tokens.conf";
  # The role a request's token grants: the map in the rendered tokens file sets $observability_role
  only = role: ''
    if ($observability_role != ${role}) {
      return 403;
    }
    proxy_set_header Authorization "";
    proxy_read_timeout 300s;
  '';
  readOnly = upstream: {
    proxyPass = upstream;
    proxyWebsockets = true; # Loki's live tail
    extraConfig = only "read" + ''
      limit_except GET POST {
        deny all;
      }
    '';
  };
  deny = {
    return = "403";
  };
in
{
  options.server.observability.proxy = {
    listenAddress = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Address of the proxy: the host's NetBird IP. null: no proxy, the stack is reachable from this host only.";
    };

    port = mkOption {
      type = types.port;
      default = 3100;
      description = "Port of the proxy (on listenAddress; Loki's 3100 is on 127.0.0.1).";
    };
  };

  config = lib.mkIf (obs.enable && cfg.listenAddress != null) {
    assertions = [
      {
        assertion = toString (config.boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" or 0) == "1";
        message = "server.observability.proxy listens on ${cfg.listenAddress} (NetBird), which may not exist yet at boot: set boot.kernel.sysctl.\"net.ipv4.ip_nonlocal_bind\" = 1 in this host's config.";
      }
    ];

    sops.secrets = {
      loki_read_token = { };
      loki_write_token = { };
    };
    # nginx compares map strings case-insensitively, and the tokens must not contain " or \: use random hex
    sops.templates.${tokens} = {
      owner = config.services.nginx.user;
      reloadUnits = [ "nginx.service" ]; # a rotated token takes effect without a deploy
      content = ''
        map $http_authorization $observability_role {
          default "";
          "Bearer ${config.sops.placeholder.loki_read_token}" read;
          "Bearer ${config.sops.placeholder.loki_write_token}" write;
        }
      '';
    };

    services.nginx = {
      enable = true;
      # A map key is "Bearer " + the token (64 hex chars): longer than the default bucket of 64 bytes
      mapHashBucketSize = 128;
      appendHttpConfig = "include ${config.sops.templates.${tokens}.path};";
      virtualHosts.observability = {
        listen = [
          {
            addr = cfg.listenAddress;
            inherit (cfg) port;
          }
        ];
        locations = {
          "= /loki/api/v1/push" = {
            proxyPass = "http://127.0.0.1:${toString obs.logGateway.port}";
            extraConfig = only "write" + ''
              limit_except POST {
                deny all;
              }
            '';
          };
          "= /loki/api/v1/delete" = deny;
          "/loki/api/v1/" = readOnly "http://127.0.0.1:${toString obs.loki.port}";
          "= /api/v1/write" = deny;
          "/api/v1/admin/" = deny;
          "/api/v1/otlp/" = deny;
          "/api/v1/" = readOnly "http://127.0.0.1:${toString obs.prometheus.port}";
          "/" = deny;
        };
      };
    };

    networking.firewall.interfaces.${config.services.netbird.clients.wt0.interface}.allowedTCPPorts = [
      cfg.port
    ];
  };
}
