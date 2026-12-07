{
  lib,
  config,
  pkgs,
  inputs,
  ...
}:
let
  inherit (lib)
    mkIf
    mkEnableOption
    mkOption
    types
    optionals
    recursiveUpdate
    ;
  cfg = config.server.grafana;
  obs = config.server.observability;
  remote = cfg.observabilityUrl != null;
  # Remote stack: its proxy (server.observability.proxy) wants the read token. The whole header value
  # comes from a file (sops template below): only a bare $__file{} keeps nixpkgs from warning about a leak.
  auth = lib.optionalAttrs remote {
    jsonData.httpHeaderName1 = "Authorization";
    secureJsonData.httpHeaderValue1 = "$__file{${config.sops.templates.grafana-loki-auth.path}}";
  };
  url = local: if remote then cfg.observabilityUrl else "http://127.0.0.1:${toString local.port}";
in
{
  options.server.grafana = {
    enable = mkEnableOption "Grafana visualization server";

    listenAddress = mkOption {
      type = types.str;
      default = "127.0.0.1";
    };

    port = mkOption {
      type = types.port;
      default = 3000;
    };

    observabilityUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "http://<netbird-ip>:3100";
      description = "Proxy of the observability stack on another host (server.observability.proxy), for both datasources. null: this host's stack, if enabled.";
    };
  };

  config = mkIf cfg.enable {

    sops.secrets = {
      grafana_key = {
        owner = "grafana";
        group = "grafana";
        mode = "0440";
      };
      grafana_oauth_client_secret = {
        owner = "grafana";
        group = "grafana";
        mode = "0440";
      };
      loki_read_token = mkIf remote { };
    };
    sops.templates.grafana-loki-auth = mkIf remote {
      content = "Bearer ${config.sops.placeholder.loki_read_token}";
      owner = "grafana";
      group = "grafana";
      mode = "0440";
    };

    # listenAddress can be the NetBird IP, which exists only once wt0 is up: the host needs
    # net.ipv4.ip_nonlocal_bind (hosts/schiggi), as for forgejo (modules/server/forgejo.nix).

    services.grafana = {
      enable = true;
      # Grafana >= 13.1 no longer bundles the Loki and Prometheus datasources; without this list it
      # downloads them (and the drilldown apps) from grafana.com at startup. Setting it turns preinstall off.
      declarativePlugins = with pkgs.grafanaPlugins; [
        prometheus
        loki
        grafana-lokiexplore-app # Logs Drilldown
        grafana-metricsdrilldown-app # Metrics Drilldown
      ];

      settings = {
        security.secret_key = "$__file{${config.sops.secrets.grafana_key.path}}";
        server = {
          http_addr = cfg.listenAddress;
          http_port = cfg.port;
          protocol = "http"; # TLS termination belongs to Traefik
          domain = "grafana.${inputs.nix-secrets.domain}";
          root_url = "https://grafana.${inputs.nix-secrets.domain}";
        };

        # "auth.basic".enabled = true;
        # "auth.anonymous" = {
        #   enabled = true;
        #   org_role = "Admin";
        # };
        "auth" = {
          signout_redirect_url = "https://authentik.${inputs.nix-secrets.domain}/application/o/grafana/end-session/";
          oauth_auto_login = true;
        };
        "auth.generic_oauth" = {
          use_pkce = true;
          name = "authentik";
          enabled = true;
          client_id = inputs.nix-secrets.grafana.clientId;
          client_secret = "$__file{${config.sops.secrets.grafana_oauth_client_secret.path}}";
          scopes = "openid email profile entitlements";
          auth_url = "https://authentik.${inputs.nix-secrets.domain}/application/o/authorize/";
          token_url = "https://authentik.${inputs.nix-secrets.domain}/application/o/token/";
          api_url = "https://authentik.${inputs.nix-secrets.domain}/application/o/userinfo/";
          # # Optionally map user entitlements to Grafana roles
          # role_attribute_path = contains(entitlements[*], 'Grafana Admins') && 'Admin' || contains(entitlements[*], 'Grafana Editors') && 'Editor' || 'Viewer'
        };
      };

      # Declarative datasource provisioning
      provision = {
        # Grafana can't change a provisioned datasource's uid (startup fails with "data source not found"): to
        # change one, delete it once with datasources.settings.deleteDatasources, then drop that again.
        datasources.settings.datasources = map (recursiveUpdate auth) (
          optionals (remote || obs.enable) [
            {
              name = "Prometheus";
              uid = "prometheus"; # fixed, like Loki's: stable references from agents and dashboards
              type = "prometheus";
              access = "proxy";
              url = url obs.prometheus;
              isDefault = true;
            }
            {
              name = "Loki";
              uid = "loki"; # fixed: the agents' logcli wrapper queries /api/datasources/proxy/uid/loki
              type = "loki";
              access = "proxy";
              url = url obs.loki;
            }
          ]
        );
      };
    };
  };
}
