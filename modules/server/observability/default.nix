# Observability stack (server.observability): Loki behind the log gateway, Prometheus, and the proxy that serves both
# over NetBird (proxy.nix). Everything else listens on 127.0.0.1. Collectors (server.alloy), node exporters
# (server.nodeExporter) and Grafana (server.grafana) can run on other hosts.
{ lib, ... }:
{
  imports = [
    ./loki.nix
    ./log-gateway.nix
    ./prometheus.nix
    ./proxy.nix
  ];

  options.server.observability.enable = lib.mkEnableOption "Loki with its log gateway, Prometheus, and the proxy if proxy.listenAddress is set";
}
