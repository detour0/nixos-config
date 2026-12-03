{
  pkgs,
  pkgsUnstable,
  inputs,
  osConfig,
  ...
}:
let
  token = osConfig.sops.secrets.GRAFANA_AGENT_TOKEN.path;
  # mcp-grafana (stdio MCP server) as the agents' Grafana service account. Claude Code starts it from the
  # home repo's .mcp.json, outside its sandbox, so it can read the token. Only the tool groups of this stack
  # (no OnCall, Pyroscope, Tempo, ...); no usage stats.
  wrapper = pkgs.writeShellApplication {
    name = "mcp-grafana";
    text = ''
      if [ ! -r ${token} ]; then
        echo "mcp-grafana: token ${token} not readable" >&2
        exit 1
      fi
      GRAFANA_SERVICE_ACCOUNT_TOKEN=$(<${token})
      export GRAFANA_SERVICE_ACCOUNT_TOKEN
      export GRAFANA_URL=https://grafana.${inputs.nix-secrets.domain}
      exec ${pkgsUnstable.mcp-grafana}/bin/mcp-grafana \
        -usage-stats disabled \
        -enabled-tools search,datasource,prometheus,loki,alerting,dashboard,folder,navigation,annotations \
        "$@"
    '';
  };
in
{
  home.packages = [ wrapper ];
}
