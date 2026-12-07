{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.server.openbao;
  port = 8200;
  host = config.networking.hostName;
  # LoadCredential copies; fixed path because the config file is not env-expanded
  creds = "/run/credentials/openbao.service";
  tls = {
    tls_cert_file = config.features.openbaoClient.caFile;
    tls_key_file = "${creds}/tls-key";
  };
in
{
  # OpenBao server, single node with raft storage. Unseals itself with a static key from sops (unattended
  # reboots). Init, auth, policies and secrets are not here: the user runs `bao operator init` once.
  imports = [ ../features/openbao-client.nix ];

  options.server.openbao = {
    enable = mkEnableOption "OpenBao server (raft, static seal from sops, TLS on the NetBird IP)";

    listenAddress = mkOption {
      type = types.str;
      description = "The host's NetBird IP; must be in the TLS cert (nix-secrets openbao.tlsCert).";
    };

    sealKeyId = mkOption {
      type = types.str;
      example = "sops-20261205";
      description = ''
        Id of the seal key in sops (openbao_seal_key: 64 hex characters, no trailing newline, or OpenBao
        refuses to start). Change it only together with a key rotation (previous_key_id/previous_key).
      '';
    };
  };

  config = mkIf cfg.enable {
    sops.secrets = {
      openbao_seal_key = { };
      bao_tls_key = { };
    };

    services.openbao = {
      enable = true;
      settings = {
        ui = true;
        api_addr = "https://${cfg.listenAddress}:${toString port}";
        cluster_addr = "https://${cfg.listenAddress}:${toString (port + 1)}";
        storage.raft = {
          path = "/var/lib/openbao";
          node_id = host;
        };
        listener = {
          # Metrics without a token, for the Prometheus on schiggi
          netbird = {
            type = "tcp";
            address = "${cfg.listenAddress}:${toString port}";
            telemetry.unauthenticated_metrics_access = true;
          }
          // tls;
          # The bao CLI on the host itself (BAO_ADDR below); same cert, it has 127.0.0.1 as a SAN
          local = {
            type = "tcp";
            address = "127.0.0.1:${toString port}";
          }
          // tls;
        };
        seal.static = {
          current_key_id = cfg.sealKeyId;
          current_key = "file://${creds}/seal-key";
        };
        telemetry = {
          prometheus_retention_time = "24h";
          disable_hostname = true;
        };
      };
    };

    systemd.services.openbao.serviceConfig = {
      # sops-nix installs the secrets during activation, before any unit starts
      LoadCredential = [
        "seal-key:${config.sops.secrets.openbao_seal_key.path}"
        "tls-key:${config.sops.secrets.bao_tls_key.path}"
      ];
      # nixpkgs: Restart=on-failure after 100 ms, which hits the start limit at boot
      RestartSec = "5s";
      # The file audit device (enabled by the bootstrap config) writes here
      LogsDirectory = "openbao";
      LogsDirectoryMode = "0700";
    };

    services.logrotate.settings.openbao = {
      files = "/var/log/openbao/*.log";
      frequency = "daily";
      rotate = 30;
      compress = true;
      missingok = true;
      notifempty = true;
      # OpenBao reopens the audit file on SIGHUP and creates it as its own (dynamic) user
      nocreate = true;
      postrotate = "${config.systemd.package}/bin/systemctl kill -s HUP openbao.service || true";
    };

    # The NetBird IP exists only once the NetBird interface is up; the host must let OpenBao bind to it
    # before that (host-wide, so set by the host, like for server.nodeExporter).
    assertions = [
      {
        assertion = toString (config.boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" or 0) == "1";
        message = "server.openbao listens on ${cfg.listenAddress} (NetBird), which may not exist yet at boot: set boot.kernel.sysctl.\"net.ipv4.ip_nonlocal_bind\" = 1 in this host's config.";
      }
    ];

    # NetBird only; a NetBird access policy limits it to schiggi and shaundi
    networking.firewall.interfaces.${config.services.netbird.clients.wt0.interface}.allowedTCPPorts = [
      port
    ];

    features.openbaoClient = {
      enable = true;
      address = "https://127.0.0.1:${toString port}";
    };
  };
}
