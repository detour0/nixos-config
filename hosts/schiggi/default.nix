{
  config,
  inputs,
  ...
}:
let
  inherit (config.myUsers) dt;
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
    ../../users/dt.nix
  ];

  networking.hostName = "schiggi";

  machine = {
    type = "headless";
    bootloader.type = "dedicated";
  };

  features.netbird = {
    enable = true;
    setupKeyFile = config.sops.secrets.nb_server_setup_key.path;
  };
  # Services bind to the NetBird IP (Forgejo, Grafana, Docker ports). At boot they can start before
  # wt0 has its address. Allow binding to an address that isn't up yet; the socket works as soon as wt0 gets it.
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  server.postgres.user = dt.name;
  # The Docker stacks reach postgres on the host (pg_hba: modules/server/postgres.nix)
  networking.firewall.trustedInterfaces = [
    "docker0"
    "br-+"
  ];

  server.forgejo = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.schiggi.netbirdIp;
    sshDomain = inputs.nix-secrets.networking.schiggi.netbirdIp;
  };
  # The only runner, in a microVM: jobs never run on schiggi itself
  server.forgejoRunners.ci = {
    id = "039361bc1d782ac5";
    scope = "homelab";
    vm = true;
  };
  server.forgejoRunnerVm.uplink = "enp1s0";

  server.jellyfin = {
    enable = true;
    owner = dt.name;
  };

  server.alloy.docker = true;

  server.prometheus.nodeTargets = map (h: "${inputs.nix-secrets.networking.${h}.netbirdIp}:9100") [
    "mrmime"
    "digda"
    "machoke"
  ];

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
