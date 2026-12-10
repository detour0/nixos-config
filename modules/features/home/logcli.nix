{
  pkgs,
  inputs,
  osConfig,
  ...
}:
let
  token = osConfig.sops.secrets.GRAFANA_AGENT_TOKEN.path;
  # Loki itself listens on machoke's 127.0.0.1 only; queries go through Grafana's datasource proxy with the
  # agents' service account token. The logs are redacted on the way in (log gateway, server.observability).
  wrapper = pkgs.writeShellApplication {
    name = "logcli";
    text = ''
      if [ ! -r ${token} ]; then
        echo "logcli: token ${token} not readable (inside the Claude Code sandbox? run logcli unsandboxed)" >&2
        exit 1
      fi
      export LOKI_ADDR=https://grafana.${inputs.nix-secrets.domain}/api/datasources/proxy/uid/loki
      export LOKI_BEARER_TOKEN_FILE=${token}
      exec ${pkgs.grafana-loki}/bin/logcli "$@"
    '';
  };
in
{
  home.packages = [ wrapper ];
}
