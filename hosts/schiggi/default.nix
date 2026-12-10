{
  config,
  inputs,
  ...
}:
let
  inherit (config.myUsers) dt;
  observabilityProxy = "http://${inputs.nix-secrets.networking.machoke.netbirdIp}:${toString config.server.observability.proxy.port}";
in
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system
    ../../modules/system/sops-server.nix
    ../../modules/profiles
    ../../modules/server/postgres.nix
    ../../modules/server/forgejo.nix
    ../../modules/server/forgejo-runner.nix
    ../../modules/server/jellyfin.nix
    ../../modules/server/node-exporter.nix
    ../../modules/server/cadvisor.nix
    ../../users/dt.nix
  ];

  networking.hostName = "schiggi";

  machine = {
    type = "headless";
    binaryCaches = [ ]; # no devenv here, so no cache beyond cache.nixos.org (profile.dev would add devenv's)
    bootloader.type = "dedicated";
  };

  features.netbird = {
    enable = true;
    setupKeyFile = config.sops.secrets.nb_server_setup_key.path;
  };
  # Services bind to the NetBird IP (Forgejo, Grafana, Docker ports). At boot they can start before
  # wt0 has its address. Allow binding to an address that isn't up yet; the socket works as soon as wt0 gets it.
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  server.postgres = {
    user = dt.name;
    databases = [
      "n8n"
      "paperless"
      "nextcloud"
      "authentik"
    ];
    # The Docker stacks reach postgres on the host
    clients = [ "172.16.0.0/12" ];
    # Scraped by the Prometheus on machoke (its NetBird access policy allows machoke on 9187)
    exporterAddress = inputs.nix-secrets.networking.schiggi.netbirdIp;
  };
  networking.firewall.trustedInterfaces = [
    "docker0"
    "br-+"
  ];

  server.forgejo = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.schiggi.netbirdIp;
    sshDomain = inputs.nix-secrets.networking.schiggi.netbirdIp;
  };
  # The only runner runs on machoke (its VM, hosts/machoke), so jobs never run on schiggi; registered here,
  # where Forgejo is
  server.forgejoRunners.nix = {
    id = "15e7d0404feb793e";
    scope = "homelab";
    mode = "register";
    secret = config.sops.secrets.forgejo_runner_nix.path;
  };
  # A rotated secret registers again (the register unit is a oneshot that otherwise stays done)
  sops.secrets.forgejo_runner_nix.restartUnits = [ "forgejo-runner-nix-register.service" ];

  server.jellyfin = {
    enable = true;
    owner = dt.name;
  };

  server.alloy.docker = true;

  # Container metrics, scraped by the Prometheus on machoke (its NetBird access policy allows machoke on 9338)
  server.cadvisor = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.schiggi.netbirdIp;
    scrapers = [ inputs.nix-secrets.networking.machoke.netbirdIp ];
  };

  # Scraped by the Prometheus on machoke
  server.nodeExporter = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.schiggi.netbirdIp;
  };

  # Logs and metrics live on machoke (server.observability there): Grafana reads and the collector pushes
  # through its proxy, with the tokens from sops
  server.observability.enable = false;
  server.grafana.observabilityUrl = observabilityProxy;
  server.alloy.gatewayUrl = observabilityProxy;

  profile = {
    monitor = {
      enable = true;
      users = [ dt.name ];
      listenAddress = inputs.nix-secrets.networking.schiggi.netbirdIp;
    };

    core = {
      enable = true;
      users = [ dt.name ];
      ssh = {
        state = "server";
        rootKeyPub = inputs.nix-secrets.server.deployPub;
        userKeyPub = inputs.nix-secrets.users.dt.sshPub;
      };
    };

    dev = {
      enable = true;
      users = [ dt.name ];
      direnv.enable = false; # repos here are only pulled and deployed
      containers = {
        enable = true;
        runtime = "docker";
        dockerRootless = false;
      };
    };

    peripherals = {
      enable = true;
      users = [ dt.name ];
      printing = true;
    };
  };

  # Do not change from 25.11!
  system.stateVersion = "25.11";
}
