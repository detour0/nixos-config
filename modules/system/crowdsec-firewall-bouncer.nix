{
  config,
  inputs,
  lib,
  ...
}:
let
  metricsPort = 60601;
in
{
  sops.secrets.crowdsecBouncerKey = {
    mode = "0600";
    owner = "root";
  };

  services.crowdsec-firewall-bouncer = {
    enable = true;
    secrets.apiKeyPath = config.sops.secrets.crowdsecBouncerKey.path;
    settings = {
      api_url = "http://127.0.0.1:8080/";
      mode = "iptables";
      iptables_chains = [
        "INPUT"
        "DOCKER-USER"
      ];
      # disable_ipv6 = true;   # only if Docker's ip6tables is off

      # Scraped by the Prometheus on machoke (server.observability.prometheus.crowdsecTargets)
      prometheus = {
        enabled = true;
        listen_addr = inputs.nix-secrets.networking.digda.netbirdIp;
        listen_port = metricsPort;
      };
    };
  };

  # NetBird only; a NetBird access policy limits it to machoke
  networking.firewall.interfaces.${config.services.netbird.clients.wt0.interface}.allowedTCPPorts = [
    metricsPort
  ];

  # DOCKER-USER only exists once dockerd is up
  systemd.services.crowdsec-firewall-bouncer = {
    after = [ "docker.service" ];
    wants = [ "docker.service" ];
    # The LAPI runs in the crowdsec container and is not up yet at boot; keep retrying
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "10s";
    };
  };

  # The 26.11 module creates its register dir owned by crowdsec even without registerBouncer;
  # that user doesn't exist here (the LAPI runs in Docker), so systemd-tmpfiles would log an error
  systemd.tmpfiles.settings."10-crowdsec-firewall-bouncer" = lib.mkForce { };
}
