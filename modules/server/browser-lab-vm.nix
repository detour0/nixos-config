# The browser-lab microVM (server.browserLabVm): an agent session lives in it and works on its own (Claude Code with
# --dangerously-skip-permissions, sudo and Docker inside the VM). Plan: home repo notes/agent-browser-plan.md.
#   Out: the internet, plus crw and Forgejo through the gateway (server.gateway, TLS passthrough by SNI to schiggi's
#        frontend-gateway entrypoint). Nothing else on this host, the LAN or NetBird.
#   In:  ports from this host's NetBird IP into the VM through the gateway (tcp/udp), ssh to start with.
#   Kept: /home (the agent, repo clones, ~/.claude). Wipeable: /var (Docker), the Nix store overlay.
#   Secrets (crw key, Forgejo token) in a directory of their own, shared read-only; nothing of the host's /run/secrets.
# First boot (agent-init) installs Claude Code and clones the home repo; every start (agent-start) pulls it and opens
# the tmux session "agent". The Claude Code login is done once by hand: ssh in, tmux attach -t agent.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (lib)
    attrNames
    concatMapStrings
    escapeShellArg
    escapeShellArgs
    mapAttrs
    mkIf
    mkOption
    types
    ;
  cfg = config.server.browserLabVm;
  inherit (config.microvm) stateDir;
  inherit (inputs.nix-secrets) domain;

  vmName = "browser-lab";
  tap = "vm-browser-lab"; # at most 15 characters
  # The /30 between host and VM (nix-secrets): 10.250.0.4/30, next to the runner VM's 10.250.0.0/30
  inherit (inputs.nix-secrets.networking.machoke.browserLab) hostAddr vmAddr;
  mac = "02:00:00:fa:00:06";
  # The agent's uid/gid, the same on both sides of the secrets share (virtiofs passes ids through)
  agentId = 2000;
  agent = "agent";
  gatewayPort = config.server.gateway.listeners.${vmName}.tls.port;
  blockedNets = [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10" # CGNAT, NetBird
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "224.0.0.0/3" # multicast, reserved, broadcast
  ];
  secretsDir = "/run/browser-lab-secrets"; # host: tmpfs; guest: the same path, read-only
  crwKeyPath = "${secretsDir}/crw_key";
  tokenPath = "${secretsDir}/forgejo_token";
  storeImages = [
    "nix-store.img"
    "nix-var.img"
  ];
  varImage = "var.img";
  homeImage = "home.img";
  journalDir = "${stateDir}/${vmName}/journal";
  forgejoHost = "git.${domain}";
  gitConfig = import ./browser-lab-git.nix {
    url = "https://${forgejoHost}/";
    tokenFile = tokenPath;
    user = cfg.forgejoUser;
    email = "${cfg.forgejoUser}@noreply.${domain}";
  };

  # fj with the VM's own token (shaundi's wrapper, features/home/fj.nix, reads shaundi's sops secret)
  fj = pkgs.writeShellApplication {
    name = "fj";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      d=$(mktemp -d)
      trap 'rm -rf "$d"' EXIT
      mkdir "$d/forgejo-cli"
      jq -n --rawfile t ${tokenPath} --arg h ${forgejoHost} \
        '{hosts: {($h): {type: "Application", token: ($t | rtrimstr("\n"))}}, aliases: {forgejo: $h}, default_ssh: [$h]}' \
        >"$d/forgejo-cli/keys.json"
      XDG_DATA_HOME=$d ${pkgs.forgejo-cli}/bin/fj -H https://${forgejoHost} "$@"
    '';
  };

  guest =
    { config, ... }:
    let
      home = "/home/${agent}";
      repo = "${home}/workspace/home";
    in
    {
      system.stateVersion = "26.11";
      networking.hostName = vmName;

      microvm = {
        hypervisor = "cloud-hypervisor";
        vsock.cid = 4; # the runner VM has 3
        inherit (cfg) vcpu;
        mem = cfg.memory;
        interfaces = [
          {
            type = "tap";
            id = tap;
            inherit mac;
          }
        ];
        shares = [
          {
            tag = "ro-store";
            source = "/nix/store";
            mountPoint = "/nix/.ro-store";
            proto = "virtiofs";
            readOnly = true;
          }
          {
            tag = "secrets";
            source = secretsDir;
            mountPoint = secretsDir;
            proto = "virtiofs";
            readOnly = true;
          }
          {
            tag = "journal";
            source = journalDir;
            mountPoint = "/var/log/journal";
            proto = "virtiofs";
          }
        ];
        writableStoreOverlay = "/nix/.rw-store";
        volumes = [
          {
            image = builtins.elemAt storeImages 0;
            mountPoint = config.microvm.writableStoreOverlay;
            size = cfg.storeSize;
          }
          {
            image = builtins.elemAt storeImages 1;
            mountPoint = "/nix/var";
            size = 1024;
          }
          {
            image = varImage;
            mountPoint = "/var";
            size = cfg.varSize;
          }
          {
            image = homeImage;
            mountPoint = "/home";
            size = cfg.homeSize;
          }
        ];
        # As in forgejo-runner-vm.nix: the overlay and the Nix database start fresh when the VM's system changes
        preStart = ''
          sys=${config.system.build.toplevel}
          if [ "$(cat store-system 2>/dev/null)" != "$sys" ]; then
            rm -f ${escapeShellArgs storeImages}
            echo "$sys" > store-system
          fi
        '';
      };
      fileSystems."/nix/var".neededForBoot = true;
      fileSystems."/var".neededForBoot = true;
      fileSystems."/home".neededForBoot = true;
      services.journald.settings.Journal.SystemMaxUse = "96M";

      networking = {
        useNetworkd = true;
        useDHCP = false;
        enableIPv6 = false;
        # crw and Forgejo through the gateway on the host side of the link
        hosts.${hostAddr} = [
          "crw.${domain}"
          forgejoHost
        ];
      };
      systemd.network.networks."10-uplink" = {
        matchConfig.MACAddress = mac;
        address = [ "${vmAddr}/30" ];
        gateway = [ hostAddr ];
        dns = config.networking.nameservers;
        networkConfig.LinkLocalAddressing = "no";
      };
      networking.nameservers = cfg.nameservers;

      users.mutableUsers = false;
      users.groups.${agent}.gid = agentId;
      users.users.${agent} = {
        isNormalUser = true;
        uid = agentId;
        group = agent;
        extraGroups = [
          "wheel"
          "docker"
        ];
        openssh.authorizedKeys.keys = cfg.sshKeys;
      };
      # The VM is the boundary: the agent is root in it anyway
      security.sudo.wheelNeedsPassword = false;
      services.openssh = {
        enable = true;
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
          PermitRootLogin = "no";
        };
      };

      virtualisation.docker = {
        enable = true;
        autoPrune = {
          enable = true;
          dates = "weekly";
          flags = [ "--all" ];
        };
      };

      # The native Claude Code binary (installed by agent-init, updates itself) is a generic Linux binary
      programs.nix-ld.enable = true;
      programs.direnv.enable = true;
      programs.tmux = {
        enable = true;
        # One socket for agent-start (a service, no XDG_RUNTIME_DIR) and ssh logins: /tmp/tmux-2000, not /run/user
        secureSocket = false;
      };
      programs.git = {
        enable = true;
        config = gitConfig;
      };
      environment.localBinInPath = true;
      environment.systemPackages = with pkgs; [
        curl
        wget
        jq
        ripgrep
        fd
        tree
        htop
        file
        unzip
        zip
        gnumake
        python3
        nodejs
        neovim
        ffmpeg
        just
        nixfmt
        fj
      ];

      nix.settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        min-free = 2 * 1024 * 1024 * 1024;
        max-free = 8 * 1024 * 1024 * 1024;
      };
      systemd.services.nix-daemon.environment.TMPDIR = "/var/tmp";

      # First boot: every step skips itself when done (/home is kept), so it really runs once. Fails and retries
      # while the internet or Forgejo is not there yet.
      systemd.services.agent-init = {
        description = "browser-lab: install Claude Code, clone the home repo";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        path = with pkgs; [
          bash
          coreutils
          curl
          git
          direnv
          gnutar
          gzip
          gnugrep
          gnused
          findutils
          which
        ];
        environment.HOME = home;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = agent;
          Restart = "on-failure";
          RestartSec = 60;
          WorkingDirectory = home;
        };
        script = ''
          set -euo pipefail
          if [ ! -x ~/.local/bin/claude ]; then
            curl -fsSL https://claude.ai/install.sh | bash
          fi
          if [ ! -d ${repo}/.git ]; then
            mkdir -p "$(dirname ${repo})"
            git clone forgejo@forgejo:homelab/home.git ${repo}
          fi
          # Rewritten on every start, so a rotated key takes effect
          (umask 077; printf 'CRW_API_KEY=%s\n' "$(cat ${crwKeyPath})" > ${repo}/.env)
          ${repo}/link.sh
          direnv allow ${repo}
        '';
      };

      # Every start: pull the home repo (agents never commit to its main checkout) and open the tmux session
      systemd.services.agent-start = {
        description = "browser-lab: pull the home repo, start the tmux session agent";
        wantedBy = [ "multi-user.target" ];
        requires = [ "agent-init.service" ];
        after = [ "agent-init.service" ];
        path = with pkgs; [
          bash
          coreutils
          git
          tmux
        ];
        environment.HOME = home;
        serviceConfig = {
          Type = "oneshot";
          # The tmux server stays in this unit's cgroup while the unit counts as active
          RemainAfterExit = true;
          User = agent;
          WorkingDirectory = home;
        };
        script = ''
          git -C ${repo} pull --ff-only || echo "home repo: pull failed, keeping the old state"
          if ! tmux has-session -t agent 2>/dev/null; then
            tmux new-session -d -s agent -c ${repo}
            tmux send-keys -t agent 'claude --dangerously-skip-permissions' Enter
          fi
        '';
      };
    };

  wipe = pkgs.writeShellApplication {
    name = "browser-lab-wipe";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if [ "$(id -u)" != 0 ]; then
        echo "run as root (sudo browser-lab-wipe)" >&2
        exit 1
      fi
      systemctl stop ${escapeShellArg "microvm@${vmName}.service"}
      cd ${escapeShellArg "${stateDir}/${vmName}"}
      rm -f ${escapeShellArgs (storeImages ++ [ varImage ])} store-system
      systemctl start ${escapeShellArg "microvm@${vmName}.service"}
      echo "${vmName}: /var and the store overlay wiped (/home kept), VM started fresh"
    '';
  };
in
{
  imports = [
    inputs.microvm.nixosModules.host
    ./gateway.nix
  ];

  options.server.browserLabVm = {
    enable = lib.mkEnableOption "the browser-lab microVM";
    uplink = mkOption {
      type = types.str;
      example = "enp1s0";
      description = "The host's interface to the internet; the VM's traffic is NATed out through it.";
    };
    crwKeyFile = mkOption {
      type = types.str;
      description = "File with the VM's own crw API key (e.g. a sops secret path); copied into the VM's share.";
    };
    forgejoTokenFile = mkOption {
      type = types.str;
      description = "File with the API token of forgejoUser; copied into the VM's share.";
    };
    forgejoUser = mkOption {
      type = types.str;
      default = inputs.nix-secrets.agents.claude.name;
      defaultText = "the agents' Forgejo user (nix-secrets agents.claude)";
      description = "Forgejo user of forgejoTokenFile's token (git over HTTPS, fj).";
    };
    sshKeys = mkOption {
      type = types.listOf types.str;
      default = [ inputs.nix-secrets.users.dt.sshPub ];
      description = "Public keys that may ssh in as the agent user.";
    };
    inbound = {
      address = mkOption {
        type = types.str;
        description = "This host's address the forwarded ports listen on (its NetBird IP).";
      };
      interface = mkOption {
        type = types.str;
        default = config.services.netbird.clients.wt0.interface or "nb-wt0";
        defaultText = "the NetBird interface";
      };
      tcp = mkOption {
        type = types.attrsOf types.port;
        default = {
          "2222" = 22;
        };
        description = "Port on inbound.address (a string) -> port in the VM.";
      };
      udp = mkOption {
        type = types.attrsOf types.port;
        default = { };
      };
    };
    nameservers = mkOption {
      type = types.listOf types.str;
      default = config.networking.nameservers;
      defaultText = "the host's nameservers";
      description = "Public resolvers: the VM cannot reach the host's or the LAN's.";
    };
    # Sizes in MiB; the VM's root is a tmpfs of up to half the RAM
    vcpu = mkOption {
      type = types.ints.positive;
      default = 2;
    };
    memory = mkOption {
      type = types.ints.positive;
      default = 10240;
    };
    storeSize = mkOption {
      type = types.ints.positive;
      default = 20480;
    };
    varSize = mkOption {
      type = types.ints.positive;
      default = 35840;
      description = "/var: Docker images and build cache, browser profiles. Wipeable.";
    };
    homeSize = mkOption {
      type = types.ints.positive;
      default = 20480;
      description = "/home: the agent's home, kept across wipes.";
    };
  };

  config = mkIf cfg.enable {
    # Stronger than forgejo-runner-vm.nix's mkDefault false on a host without a runner VM
    microvm.host.enable = lib.mkOverride 999 true;
    microvm.vms.${vmName} = {
      config = guest;
      # A deploy does not cut off the agent's running sessions: restart by hand (systemctl restart microvm@${vmName})
      restartIfChanged = false;
    };

    server.gateway.listeners = {
      # Out: crw and Forgejo only; the routes (upstreams) are set by the host
      ${vmName} = {
        address = hostAddr;
        interface = tap;
      };
      # In: from the NetBird IP into the VM
      "${vmName}-in" = {
        inherit (cfg.inbound) address interface;
        tcp = mapAttrs (_: p: "${vmAddr}:${toString p}") cfg.inbound.tcp;
        udp = mapAttrs (_: p: "${vmAddr}:${toString p}") cfg.inbound.udp;
      };
    };

    systemd.services = {
      # The VM's share holds exactly these two files, owned by the agent's ids
      browser-lab-secrets = {
        description = "browser-lab: copy the VM's secrets into its share";
        before = [ "microvm-virtiofsd@${vmName}.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          install -d -m 0500 -o ${toString agentId} -g ${toString agentId} ${secretsDir}
          install -m 0400 -o ${toString agentId} -g ${toString agentId} ${escapeShellArg cfg.crwKeyFile} ${crwKeyPath}
          install -m 0400 -o ${toString agentId} -g ${toString agentId} ${escapeShellArg cfg.forgejoTokenFile} ${tokenPath}
        '';
      };
      "microvm-virtiofsd@${vmName}" = {
        requires = [ "browser-lab-secrets.service" ];
        after = [ "browser-lab-secrets.service" ];
      };
      "microvm-tap-interfaces@${vmName}".serviceConfig.ExecStartPost = [
        "${pkgs.iproute2}/bin/ip addr replace ${hostAddr}/30 dev ${tap}"
        "${pkgs.procps}/bin/sysctl -w net.ipv6.conf.${tap}.disable_ipv6=1"
      ];
    };

    networking = {
      networkmanager.unmanaged = [ "interface-name:${tap}" ];
      nat = {
        enable = true;
        internalInterfaces = [ tap ];
        externalInterface = cfg.uplink;
      };
      # mangle PREROUTING: after connection tracking (unlike the runner's raw chain), so replies to connections
      # into the VM (the gateway's ssh forward) pass; still before any DNAT, INPUT or FORWARD. Order: spoofed
      # sources, replies, the gateway port, nothing local or private, a log line per new connection, the internet.
      firewall.extraCommands = ''
        iptables -w -t mangle -N browser-lab-vm 2>/dev/null || true
        iptables -w -t mangle -F browser-lab-vm
        iptables -w -t mangle -D PREROUTING -i ${tap} -j browser-lab-vm 2>/dev/null || true
        iptables -w -t mangle -I PREROUTING -i ${tap} -j browser-lab-vm
        iptables -w -t mangle -A browser-lab-vm ! -s ${vmAddr} -j DROP
        iptables -w -t mangle -A browser-lab-vm -m conntrack --ctdir REPLY -j RETURN
        iptables -w -t mangle -A browser-lab-vm -d ${hostAddr} -p tcp --dport ${toString gatewayPort} -j RETURN
        iptables -w -t mangle -A browser-lab-vm -m addrtype --dst-type LOCAL -j DROP
        ${concatMapStrings (net: ''
          iptables -w -t mangle -A browser-lab-vm -d ${net} -j DROP
        '') blockedNets}
        iptables -w -t mangle -A browser-lab-vm -m conntrack --ctstate NEW -m limit --limit 20/min --limit-burst 50 \
          -j LOG --log-prefix "browser-lab-vm new: "
        ip6tables -w -t raw -D PREROUTING -i ${tap} -j DROP 2>/dev/null || true
        ip6tables -w -t raw -I PREROUTING -i ${tap} -j DROP
      '';
      firewall.extraStopCommands = ''
        iptables -w -t mangle -D PREROUTING -i ${tap} -j browser-lab-vm 2>/dev/null || true
        ip6tables -w -t raw -D PREROUTING -i ${tap} -j DROP 2>/dev/null || true
      '';
    };

    # As for the runner VM: the VM's journal on a RAM disk the host's Alloy reads
    fileSystems.${journalDir} = {
      device = "none";
      fsType = "tmpfs";
      options = [
        "size=128M"
        "nr_inodes=10k"
        "mode=0755"
        "nosuid"
        "nodev"
        "noexec"
      ];
    };
    systemd.tmpfiles.rules = [
      "d ${journalDir}/${
        lib.replaceStrings [ "-" ] [ "" ] config.microvm.vms.${vmName}.config.config.microvm.machineId
      } 2755 root systemd-journal -"
    ];

    environment.systemPackages = [ wipe ];

    assertions = [
      {
        assertion = config.server.gateway.listeners.${vmName}.tls.routes != { };
        message = "server.browserLabVm: set server.gateway.listeners.${vmName}.tls.routes (crw, Forgejo).";
      }
    ];
  };
}
