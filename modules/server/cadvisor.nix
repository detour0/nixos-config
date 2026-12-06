# Container metrics (server.cadvisor, imported by the host): cAdvisor for this host's Docker containers (CPU, memory,
# network, block I/O), scraped by the observability stack's Prometheus (job cadvisor,
# server.observability.prometheus.cadvisorTargets).
# It runs as root, unlike Alloy behind its read-only socket proxy: with Docker's containerd image store (driver
# overlayfs) cAdvisor finds a container's root fs through containerd's socket, which no Docker API proxy stands in
# for. So the unit is locked down instead: read-only file system, reachable from the scrapers' addresses only.
{
  config,
  lib,
  ...
}:
let
  inherit (lib)
    concatStringsSep
    mkEnableOption
    mkMerge
    mkIf
    mkOption
    types
    ;
  cfg = config.server.cadvisor;
in
{
  options.server.cadvisor = {
    enable = mkEnableOption "cAdvisor: resource use per Docker container";

    listenAddress = mkOption {
      type = types.str;
      default = "127.0.0.1";
      description = "Address to listen on: 127.0.0.1, or the host's NetBird IP for a Prometheus on another host.";
    };

    port = mkOption {
      type = types.port;
      default = 9338;
      description = "Port to listen on (cAdvisor's default 8080 is too common).";
    };

    scrapers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "<netbird-ip of the observability host>" ];
      description = "Addresses besides localhost that may reach cAdvisor (the Prometheus host's NetBird IP).";
    };

    interface = mkOption {
      type = types.str;
      default = config.services.netbird.clients.wt0.interface;
      defaultText = lib.literalExpression "config.services.netbird.clients.wt0.interface";
      description = "Interface the port is opened on when listenAddress isn't 127.0.0.1.";
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      services.cadvisor = {
        enable = true;
        inherit (cfg) listenAddress port;
        extraOptions = [
          # Docker containers and the root cgroup only, not every systemd unit
          "-docker_only=true"
          # dockerd runs its own containerd unless the system one is on
          "-containerd=${
            if config.virtualisation.containerd.enable then
              "/run/containerd/containerd.sock"
            else
              "/run/docker/containerd/containerd.sock"
          }"
          "-housekeeping_interval=15s"
          # Only the compose labels become Prometheus labels (container_label_com_docker_compose_*)
          "-store_container_labels=false"
          "-whitelisted_container_labels=com.docker.compose.project,com.docker.compose.service"
          # cAdvisor's defaults, plus percpu (one series per core) and disk (du over each root fs)
          "-disable_metrics=${
            concatStringsSep "," [
              "advtcp"
              "cpu_topology"
              "cpuset"
              "disk"
              "hugetlb"
              "memory_numa"
              "percpu"
              "process"
              "referenced_memory"
              "resctrl"
              "sched"
              "tcp"
              "udp"
            ]
          }"
        ];
      };

      # nixpkgs' postStart polls listenAddress until cAdvisor answers. On the NetBird IP that hangs: the unit may not
      # reach its own address (IPAddressAllow), and at boot the address doesn't exist yet. Nothing waits on cAdvisor.
      systemd.services.cadvisor.postStart = lib.mkForce "";

      systemd.services.cadvisor.serviceConfig = {
        # Reads cgroups, /proc and the Docker and containerd sockets; writes nothing
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        PrivateTmp = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        NoNewPrivileges = true;
        LockPersonality = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        # Only localhost and the Prometheus host
        IPAddressDeny = "any";
        IPAddressAllow = [ "localhost" ] ++ cfg.scrapers;
      };
    }

    # On the NetBird IP: same pattern as server.nodeExporter
    (mkIf (cfg.listenAddress != "127.0.0.1") {
      # The NetBird IP exists only once the NetBird interface is up; the host must let cAdvisor bind to it before that
      assertions = [
        {
          assertion = toString (config.boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" or 0) == "1";
          message = "server.cadvisor listens on ${cfg.listenAddress} (NetBird), which may not exist yet at boot: set boot.kernel.sysctl.\"net.ipv4.ip_nonlocal_bind\" = 1 in this host's config.";
        }
      ];

      # NetBird only; a NetBird access policy limits it to the Prometheus host
      networking.firewall.interfaces.${cfg.interface}.allowedTCPPorts = [
        cfg.port
      ];
    })
  ]);
}
