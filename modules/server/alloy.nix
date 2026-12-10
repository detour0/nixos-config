# Log collector (server.alloy): this host's journal, Forgejo's Actions logs and its Docker containers, pushed to
# the log gateway (server.observability), which redacts secrets before anything reaches Loki.
{
  config,
  lib,
  ...
}:
let
  inherit (lib)
    any
    attrNames
    concatMapStrings
    filter
    mkEnableOption
    mkIf
    mkOption
    optionalString
    replaceStrings
    types
    ;
  cfg = config.server.alloy;
  host = config.networking.hostName;
  fjData = "${config.services.forgejo.stateDir}/data";
  actionsLog = "${fjData}/actions_log";
  inherit (cfg) docker;
  # Without a local stack, the gateway sits behind another host's proxy, which wants the write token
  remote = !config.server.observability.enable;
  # Read-only Docker API for Alloy (socket proxy below): never the real socket, which is root-equivalent
  proxyDir = "/run/docker-log-proxy";
  # microVMs that share their journal with the host (e.g. the Forgejo runner VM)
  vms = config.microvm.vms or { };
  journalVms = filter (
    vm: any (s: s.mountPoint == "/var/log/journal") vms.${vm}.config.config.microvm.shares
  ) (attrNames vms);
in
{
  options.server.alloy = {
    enable = mkEnableOption "Alloy log collector";
    gatewayUrl = mkOption {
      type = types.nullOr types.str;
      default =
        if remote then null else "http://127.0.0.1:${toString config.server.observability.logGateway.port}";
      defaultText = "the local log gateway (server.observability), else none";
      example = "http://<netbird-ip>:3100";
      description = "Log gateway that redacts and stores the logs: on another host, its proxy (server.observability.proxy).";
    };
    docker = mkEnableOption "logs of the host's Docker containers (through a read-only socket proxy)";
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.gatewayUrl != null;
        message = "server.alloy: no local observability stack, so set server.alloy.gatewayUrl to another host's proxy.";
      }
    ];
    sops.secrets.loki_write_token = mkIf remote { owner = "alloy"; };

    services.alloy.enable = true;
    # The WAL of loki.write (here and in the log gateway, server.observability) is experimental in Alloy 1.22
    services.alloy.extraFlags = [ "--stability.level=experimental" ];
    # A fixed user instead of DynamicUser, so the ACLs below can name it
    users.users.alloy = {
      isSystemUser = true;
      group = "alloy";
    };
    users.groups.alloy = { };
    systemd.services.alloy = {
      serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = "alloy";
        Group = "alloy";
      };
      wants = lib.optional docker "docker-docker-log-proxy.service";
      after = lib.optional docker "docker-docker-log-proxy.service";
    };

    environment.etc."alloy/collector.alloy".text = ''
      loki.write "gateway" {
        endpoint {
          url = "${cfg.gatewayUrl}/loki/api/v1/push"${optionalString remote "\n    bearer_token_file = \"${config.sops.secrets.loki_write_token.path}\""}
        }
        // Queue on disk under /var/lib/alloy, so entries survive an Alloy restart or a gateway outage (up to
        // max_segment_age, 1h). Holds lines before redaction, like the journal does. Experimental in 1.22.
        wal {
          enabled = true
        }
      }

      loki.relabel "journal" {
        forward_to = []
        rule {
          source_labels = ["__journal__systemd_unit"]
          target_label  = "unit"
        }
        rule {
          source_labels = ["__journal_priority_keyword"]
          target_label  = "level"
        }
      }

      loki.source.journal "host" {
        max_age       = "12h"
        relabel_rules = loki.relabel.journal.rules
        labels        = {host = "${host}", source = "journal"}
        forward_to    = [loki.write.gateway.receiver]
      }
    ''
    + concatMapStrings (vm: ''

      // microVM ${vm}: its journal share on the host (written by the VM, so its content is untrusted)
      loki.source.journal "${replaceStrings [ "-" ] [ "_" ] vm}" {
        path          = "${config.microvm.stateDir}/${vm}/journal"
        max_age       = "12h"
        relabel_rules = loki.relabel.journal.rules
        labels        = {host = "${vm}", source = "journal"}
        forward_to    = [loki.write.gateway.receiver]
      }
    '') journalVms
    + optionalString config.services.forgejo.enable ''

      // Forgejo writes a job's log once the job has finished: <owner>/<repo>/<xx>/<task id>.log
      local.file_match "forgejo_actions" {
        path_targets = [{"__path__" = "${actionsLog}/*/*/*/*.log"}]
        // Each file is complete when it appears; without this, Alloy keeps one reader per log for a year
        ignore_older_than = "24h"
      }

      loki.source.file "forgejo_actions" {
        targets    = local.file_match.forgejo_actions.targets
        forward_to = [loki.process.forgejo_actions.receiver]
      }

      loki.process "forgejo_actions" {
        stage.regex {
          source     = "filename"
          expression = `actions_log/(?P<repo>[^/]+/[^/]+)/[0-9a-f]+/(?P<task>[0-9]+)\.log$`
        }
        stage.labels {
          values = {repo = "", task = ""}
        }
        // Each line starts with its UTC timestamp
        stage.regex {
          expression = `^(?P<ts>\S+) (?P<msg>.*)$`
        }
        stage.timestamp {
          source = "ts"
          format = "RFC3339Nano"
        }
        stage.output {
          source = "msg"
        }
        stage.static_labels {
          values = {host = "${host}", source = "forgejo-actions"}
        }
        stage.label_drop {
          values = ["filename"]
        }
        forward_to = [loki.write.gateway.receiver]
      }
    ''
    + optionalString docker ''

      discovery.docker "containers" {
        host = "unix://${proxyDir}/docker.sock"
      }

      discovery.relabel "containers" {
        targets = discovery.docker.containers.targets
        rule {
          source_labels = ["__meta_docker_container_name"]
          regex         = "/(.*)"
          target_label  = "container"
        }
        rule {
          source_labels = ["__meta_docker_container_label_com_docker_compose_project"]
          target_label  = "compose_project"
        }
      }

      loki.source.docker "containers" {
        host       = "unix://${proxyDir}/docker.sock"
        targets    = discovery.relabel.containers.output
        labels     = {host = "${host}", source = "docker"}
        forward_to = [loki.write.gateway.receiver]
      }
    '';

    systemd.tmpfiles.rules =
      lib.optionals config.services.forgejo.enable [
        # Read access to the Actions logs only: through the state dirs, but nothing else in them (app.ini, repos)
        "d ${actionsLog} 0750 ${config.services.forgejo.user} ${config.services.forgejo.group} -"
        "a+ ${config.services.forgejo.stateDir} - - - - u:alloy:--x"
        "a+ ${fjData} - - - - u:alloy:--x"
        # Forgejo writes through actions_log/tmp and renames, so new files inherit the default entry
        "A+ ${actionsLog} - - - - u:alloy:r-X,d:u:alloy:r-X"
      ]
      ++ lib.optionals docker [
        # The proxy (uid 65534) creates its socket here; only alloy may enter
        "d ${proxyDir} 0750 65534 alloy -"
      ];

    # Read-only Docker API: container list, inspect and logs. Inspect includes container env vars; they stay in Alloy,
    # and log lines pass the gateway's secret filter.
    # The proxy reads the Docker daemon's socket, so it runs on that daemon (unit docker-docker-log-proxy)
    virtualisation.oci-containers.backend = mkIf docker "docker";
    virtualisation.oci-containers.containers = mkIf docker {
      docker-log-proxy = {
        # Pinned by digest (the multi-arch index): a tag can be pushed again, and this container holds the root socket
        image = "wollomatic/socket-proxy:1.14.0@sha256:fead157c4de4092461267092be49c993c2e6dd296a54c89ed04b8c870016b045";
        user = "65534:${toString config.ids.gids.docker}";
        volumes = [
          "/var/run/docker.sock:/var/run/docker.sock:ro"
          "${proxyDir}:${proxyDir}"
        ];
        cmd = [
          "-proxysocketendpoint=${proxyDir}/docker.sock"
          "-proxysocketendpointfilemode=0666"
          "-allowGET=(/v1\.[0-9]+)?/(_ping|version|networks|containers/json|containers/[a-zA-Z0-9_.-]+/(json|logs))"
          "-allowHEAD=(/v1\.[0-9]+)?/_ping"
        ];
        extraOptions = [
          "--network=none"
          "--read-only"
          "--cap-drop=ALL"
          "--security-opt=no-new-privileges"
          "--memory=64m"
        ];
      };
    };
  };
}
