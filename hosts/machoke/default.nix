{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.myUsers) dt;
in
{
  imports = [
    inputs.disko.nixosModules.disko
    ./hardware-configuration.nix
    ./disk-config.nix
    ../../modules/system
    ../../modules/system/sops-machoke.nix
    ../../modules/profiles
    ../../modules/server/node-exporter.nix
    ../../modules/server/observability
    ../../modules/server/alloy.nix
    ../../modules/server/forgejo-runner.nix
    ../../modules/server/postgres.nix
    ../../modules/server/llm.nix
    ../../modules/server/browser-lab-vm.nix
    ../../users/dt.nix
  ];

  networking.hostName = "machoke";

  machine = {
    type = "headless";
    bootloader.type = "dedicated";
  };

  # Data drive (sda1), kept out of disko (disk-config.nix): plugged in after the install, never formatted.
  # nofail: boot goes on without it instead of stopping in emergency mode.
  fileSystems."/storage" = {
    device = "/dev/disk/by-uuid/7afc0379-6ca9-4174-b38e-db5b8310cc97";
    fsType = "ext4";
    options = [ "nofail" ];
  };

  # Swap file instead of a partition: resizable without repartitioning. NixOS creates it at boot.
  # Overflow only (32 GB RAM, no hibernation): more mostly drags out thrashing before the OOM killer acts.
  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 16 * 1024; # MiB
    }
  ];

  services.journald.settings.Journal.Storage = "persistent";

  # Builds here (deploy-rs builds on the host) use 2 of the 4 threads each, so a long one leaves room for the rest
  nix.settings.cores = 2;

  # GTX 1080 (Pascal): the 580 branch is the last driver with it, and only the closed kernel module supports it.
  # videoDrivers loads the driver (and blacklists nouveau) also without a display server.
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.graphics.enable = true;
  hardware.nvidia = {
    package = config.boot.kernelPackages.nvidiaPackages.legacy_580;
    open = false;
    nvidiaPersistenced = true; # keeps the GPU initialised between requests
    nvidiaSettings = false; # GUI tool, headless
  };

  # llama-server on the GPU, over NetBird (modules/server/llm.nix); dt copies models into /var/lib/llm-models
  server.llm = {
    listenAddress = inputs.nix-secrets.networking.machoke.netbirdIp;
    modelsOwner = dt.name;
  };

  features.netbird.enable = true;

  # Scraped by the local Prometheus
  server.nodeExporter = {
    enable = true;
    listenAddress = inputs.nix-secrets.networking.machoke.netbirdIp;
  };

  # Logs and metrics of every host. Grafana (schiggi) reads and collectors push through the proxy, with the
  # tokens from sops; a NetBird access policy limits port 3100 to schiggi.
  server.observability = {
    enable = true;
    proxy.listenAddress = inputs.nix-secrets.networking.machoke.netbirdIp;
    # Their NetBird access policies allow machoke on 9100
    prometheus.nodeTargets = map (h: "${inputs.nix-secrets.networking.${h}.netbirdIp}:9100") [
      "schiggi"
      "digda"
      "mrmime"
    ];
    # server.cadvisor on these hosts; their NetBird access policies allow machoke on 9338
    prometheus.cadvisorTargets = map (h: "${inputs.nix-secrets.networking.${h}.netbirdIp}:9338") [
      "schiggi"
    ];
    # server.postgres.exporterAddress there; its NetBird access policy allows machoke on 9187
    prometheus.postgresTargets = [ "${inputs.nix-secrets.networking.schiggi.netbirdIp}:9187" ];
    # The CrowdSec bouncer; its NetBird access policy allows machoke on 60601
    prometheus.crowdsecTargets = [ "${inputs.nix-secrets.networking.digda.netbirdIp}:60601" ];
  };
  # This host's own logs, to the local log gateway
  server.alloy.enable = true;

  # CI: the runner in a microVM. Registered on schiggi (hosts/schiggi), reaches Forgejo there through Traefik
  # over NetBird (a NetBird access policy allows machoke on schiggi's 443).
  server.forgejoRunners.nix = {
    id = "15e7d0404feb793e";
    mode = "run";
    vm = true;
    capacity = 2;
    secret = config.sops.secrets.forgejo_runner_nix.path;
  };
  sops.secrets.forgejo_runner_nix.restartUnits = [ "forgejo-runner-nix-secret.service" ];
  server.forgejoRunnerVm = {
    uplink = "enp0s31f6";
    forgejoAddress = inputs.nix-secrets.networking.schiggi.netbirdIp;
    # 4 threads on this host: two stay with it (Loki, Prometheus)
    vcpu = 2;
    memory = 8192;
    storeSize = 40960;
    varSize = 40960;
  };

  # The browser-lab microVM: an agent session lives in it (home repo notes/agent-browser-plan.md). Reaches crw and
  # Forgejo only through the gateway, to schiggi's Traefik entrypoint frontend-gateway (8444; a NetBird access policy
  # allows machoke on schiggi's 8444). ssh in: <this host's NetBird IP>:2222 (a NetBird access policy for your
  # devices on machoke's 2222).
  server.browserLabVm = {
    enable = true;
    uplink = "enp0s31f6";
    inbound.address = inputs.nix-secrets.networking.machoke.netbirdIp;
    # You, and Claude Code on shaundi (its agent key): ssh browser-lab
    sshKeys = [
      inputs.nix-secrets.users.dt.sshPub
      inputs.nix-secrets.agents.claude.sshPub
    ];
    crwKeyFile = config.sops.secrets.browser_lab_crw_token.path;
    # The agents' Forgejo token (user claude), the same as shaundi's
    forgejoTokenFile = config.sops.secrets.forgejo_api_agent_token.path;
  };
  server.gateway.listeners.browser-lab.tls.routes = lib.genAttrs [
    "crw.${inputs.nix-secrets.domain}"
    "git.${inputs.nix-secrets.domain}"
  ] (_: "${inputs.nix-secrets.networking.schiggi.netbirdIp}:8444");
  sops.secrets.browser_lab_crw_token.restartUnits = [ "browser-lab-secrets.service" ];
  sops.secrets.forgejo_api_agent_token.restartUnits = [ "browser-lab-secrets.service" ];

  # PostgreSQL for schiggi's apps, reached as pg.fflaig.internal (NetBird custom zone, record -> this host's NetBird
  # IP). Over NetBird only; a NetBird access policy allows schiggi on 5432.
  server.postgres = {
    user = dt.name;
    databases = [
      "authentik"
      "paperless"
      "n8n"
      "nextcloud"
      "forgejo"
    ];
    listenAddress = inputs.nix-secrets.networking.machoke.netbirdIp;
    clients = [ "${inputs.nix-secrets.networking.schiggi.netbirdIp}/32" ];
    # Forgejo (schiggi) logs in with a password; the stack's roles keep the ones restored from schiggi's dump
    passwords.forgejo = config.sops.secrets.forgejo_db_password.path;
  };
  sops.secrets.forgejo_db_password = { };

  # Only the keys declared here log in (root: deploy, dt: dt); ~/.ssh/authorized_keys is ignored
  services.openssh.authorizedKeysInHomedir = false;

  # Only root (deploy-rs) and admins talk to the nix daemon; no service or other user can.
  # wheel is needed: home-manager activates as dt and uses the daemon. dt has sudo anyway.
  nix.settings.allowed-users = [
    "root"
    "@wheel"
  ];

  profile.core = {
    enable = true;
    users = [ dt.name ];
    ssh = {
      state = "server";
      rootKeyPub = inputs.nix-secrets.server.deployPub;
      userKeyPub = inputs.nix-secrets.users.dt.sshPub;
    };
  };

  # Claude Code's agent key, as dt only (never root): dt has sudo with password only
  users.users.${dt.name}.openssh.authorizedKeys.keys = [ inputs.nix-secrets.agents.claude.sshPub ];

  # Do not change from 26.05!
  system.stateVersion = "26.05";
}
