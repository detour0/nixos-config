# Forgejo runners with vm = true (forgejo-runner.nix): each in a microVM (microvm.nix, cloud-hypervisor).
# Jobs, including PR code from any branch, run as root-equivalent inside the VM, never on the host.
# The VM reaches only Forgejo (Traefik in front of it, and with Forgejo on this host Forgejo itself) and the
# internet; nothing else on the host, the LAN or NetBird.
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
    filterAttrs
    head
    length
    mkDefault
    mkIf
    mkMerge
    mkOption
    recursiveUpdate
    stringLength
    types
    ;
  cfg = config.server.forgejoRunners;
  vmCfg = config.server.forgejoRunnerVm;
  fj = config.server.forgejo or { };
  # Forgejo on this host ("local"), or on another one reached over forgejoInterface ("run")
  fjLocal = fj.enable or false;
  pinned = inputs.nixpkgs-forgejo.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  inherit (config.microvm) stateDir;

  vms = filterAttrs (_: inst: inst.vm) cfg;
  # At most one VM (assertion below), so one fixed /30 between host and VM
  name = head (attrNames vms);
  inst = vms.${name};
  vmName = "runner-${name}";
  tap = "vm-${name}"; # interface names have at most 15 characters
  hostAddr = "10.250.0.1";
  vmAddr = "10.250.0.2";
  mac = "02:00:00:fa:00:02";
  inherit (vmCfg)
    vcpu
    memory
    storeSize
    varSize
    forgejoAddress
    ;
  # Ports the VM may open to forgejoAddress: Traefik, and Forgejo itself when it runs on this host
  forgejoPorts = [ 443 ] ++ lib.optional fjLocal fj.port;
  # Public resolvers: the VM cannot reach the host's or the LAN's
  inherit (config.networking) nameservers;
  # Destinations the VM may not reach, besides every address of the host itself
  blockedNets = [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10" # CGNAT, NetBird
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "224.0.0.0/3" # multicast, reserved, broadcast
  ];
  secretMount = "/run/forgejo-runner-secret";
  # Volumes of the Nix store overlay and its database; the third one holds /var (Docker, runner state)
  storeImages = [
    "nix-store.img"
    "nix-var.img"
  ];
  varImage = "var.img";
  # The VM's journal on the host (shared below), read by Alloy (server.alloy)
  journalDir = "${stateDir}/${vmName}/journal";
  # Fixed port of the runner's cache proxy (actions/cache), so the guest firewall can let job containers reach it
  cacheProxyPort = 42000;

  guest =
    { config, ... }:
    {
      system.stateVersion = "26.05";
      networking.hostName = vmName;

      microvm = {
        hypervisor = "cloud-hypervisor";
        # vsock lets the guest's systemd report readiness: microvm@ becomes Type=notify and counts as started
        # only once the VM has booted. One VM per host, so a fixed CID (0-2 are reserved).
        vsock.cid = 3;
        inherit vcpu;
        mem = memory;
        interfaces = [
          {
            type = "tap";
            id = tap;
            inherit mac;
          }
        ];
        shares = [
          {
            # readOnly: virtiofsd itself refuses writes, so root in the VM cannot touch the host's store
            tag = "ro-store";
            source = "/nix/store";
            mountPoint = "/nix/.ro-store";
            proto = "virtiofs";
            readOnly = true;
          }
          {
            tag = "runner-secret";
            source = dirOf inst.secretFile;
            mountPoint = secretMount;
            proto = "virtiofs";
            readOnly = true;
          }
          {
            # microvm.machineId keeps the journal in one directory across boots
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
            size = storeSize;
          }
          {
            image = builtins.elemAt storeImages 1;
            mountPoint = "/nix/var";
            size = 1024;
          }
          {
            image = varImage;
            mountPoint = "/var";
            size = varSize;
          }
        ];
        # Runs on the host before the volumes are created. The Nix database registers the VM's own
        # system, which lies in the host's store; after an update the host may collect those paths,
        # and the registrations would point at nothing. So the overlay and the database start fresh
        # whenever the VM's system changed, and persist otherwise.
        preStart = ''
          sys=${config.system.build.toplevel}
          if [ "$(cat store-system 2>/dev/null)" != "$sys" ]; then
            rm -f ${escapeShellArgs storeImages}
            echo "$sys" > store-system
          fi
        '';
      };
      # The database must be there when the boot registers the system's paths in it
      fileSystems."/nix/var".neededForBoot = true;
      fileSystems."/var".neededForBoot = true;
      # Below the host's 128M tmpfs (journalDir) and journald's default 15% kept free; the oldest files go first
      services.journald.settings.Journal.SystemMaxUse = "96M";

      networking = {
        useNetworkd = true;
        useDHCP = false;
        enableIPv6 = false;
        # actions/checkout clones from Forgejo's ROOT_URL, which is Traefik on Forgejo's host's NetBird IP
        hosts.${forgejoAddress} = [ "git.${inputs.nix-secrets.domain}" ];
      };
      systemd.network.networks."10-uplink" = {
        matchConfig.MACAddress = mac;
        address = [ "${vmAddr}/30" ];
        gateway = [ hostAddr ];
        dns = nameservers;
        networkConfig.LinkLocalAddressing = "no";
      };

      virtualisation.docker = {
        enable = true;
        # Job images pile up on /var otherwise; --all also takes images no container uses right now
        autoPrune = {
          enable = true;
          dates = "weekly";
          flags = [ "--all" ];
        };
      };
      # Job containers sit on per-workflow bridges (br-<id>) and reach the cache proxy on the VM's address.
      # Without this the guest firewall drops them and actions/cache times out (nix:host jobs connect locally).
      networking.firewall.interfaces."br-+".allowedTCPPorts = [ cacheProxyPort ];

      nix.settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        # Collect garbage during builds once the store overlay runs low (it is reset anyway when the VM's
        # system changes). GC also deletes unregistered paths, so the host's store paths outside the VM's own
        # closure become whiteouts in the overlay; harmless, the VM could not use them without registering anyway.
        min-free = 2 * 1024 * 1024 * 1024;
        max-free = 8 * 1024 * 1024 * 1024;
      };
      # Build directories on the /var volume, not in the RAM-backed root
      systemd.services.nix-daemon.environment.TMPDIR = "/var/tmp";

      services.forgejo-runner = {
        package = pinned.forgejo-runner;
        instances.${name} = {
          enable = true;
          settings = recursiveUpdate inst.runnerSettings { cache.proxy_port = cacheProxyPort; };
          secrets.server.connections.forgejo.token_url = "${secretMount}/${baseNameOf inst.secretFile}";
          hostPackages = with pkgs; [
            bash
            coreutils
            curl
            findutils
            gawk
            git # actions/checkout: without it a tarball, no history (the PR check needs it)
            gnugrep
            gnused
            gnutar
            gzip
            jq
            config.nix.package
            nodejs
            wget
            xz
          ];
        };
      };
    };

  wipe = pkgs.writeShellApplication {
    name = "forgejo-runner-vm-wipe";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if [ "$(id -u)" != 0 ]; then
        echo "run as root (sudo forgejo-runner-vm-wipe)" >&2
        exit 1
      fi
      systemctl stop ${escapeShellArg "microvm@${vmName}.service"}
      cd ${escapeShellArg "${stateDir}/${vmName}"}
      rm -f ${escapeShellArgs (storeImages ++ [ varImage ])} store-system
      systemctl start ${escapeShellArg "microvm@${vmName}.service"}
      echo "${vmName}: volumes wiped, VM started fresh"
    '';
  };
in
{
  imports = [ inputs.microvm.nixosModules.host ];

  options.server.forgejoRunnerVm = {
    uplink = mkOption {
      type = types.str;
      example = "enp1s0";
      description = "The host's interface to the internet; the VM's traffic is NATed out through it.";
    };
    forgejoAddress = mkOption {
      type = types.str;
      default = fj.listenAddress;
      defaultText = "server.forgejo.listenAddress (Forgejo on this host)";
      description = "Address of Forgejo's host (Traefik on 443): the only address of a host or private network the VM may reach.";
    };
    forgejoInterface = mkOption {
      type = types.str;
      default = config.services.netbird.clients.wt0.interface;
      defaultText = "the NetBird interface";
      description = "Interface towards forgejoAddress when Forgejo runs on another host; the VM's traffic is NATed out through it.";
    };
    # Sizes in MiB; the VM's root is a tmpfs of up to half the RAM
    vcpu = mkOption {
      type = types.ints.positive;
      default = 2;
    };
    memory = mkOption {
      type = types.ints.positive;
      default = 3072;
    };
    storeSize = mkOption {
      type = types.ints.positive;
      default = 20480;
      description = "Writable Nix store overlay (sparse image on the host).";
    };
    varSize = mkOption {
      type = types.ints.positive;
      default = 10240;
      description = "/var: Docker images, job work directories, build directories.";
    };
  };

  config = mkMerge [
    # The host module is imported unconditionally; it only acts on a host with a VM runner
    { microvm.host.enable = mkDefault (vms != { }); }

    (mkIf (vms != { }) {
      assertions = [
        {
          assertion = length (attrNames vms) == 1;
          message = "server.forgejoRunners: at most one instance can have vm = true.";
        }
        {
          assertion = stringLength tap <= 15;
          message = "server.forgejoRunners.${name}: the name is too long for the VM's interface (${tap}).";
        }
      ];

      microvm.vms.${vmName}.config = guest;

      systemd.services = {
        # The VM's virtiofsd shares the secret's directory, so it must exist first. The runner in the
        # VM retries on its own until the registration has gone through.
        "microvm-virtiofsd@${vmName}" = {
          requires = [ "forgejo-runner-${name}-secret.service" ];
          after = [ "forgejo-runner-${name}-secret.service" ];
        };
        "microvm@${vmName}" = mkIf (inst.mode == "local") {
          wants = [ "forgejo-runner-${name}-register.service" ];
          after = [ "forgejo-runner-${name}-register.service" ];
        };
        # Host side of the tap interface: its address, and no IPv6 at all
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
          externalInterface = vmCfg.uplink;
          # Forgejo on another host: towards it with this host's address on that interface, which the other
          # side knows (for NetBird: an allowed IP of this peer), not with the VM's
          extraCommands = lib.optionalString (!fjLocal) ''
            iptables -w -t nat -A nixos-nat-post -s ${vmAddr} -o ${vmCfg.forgejoInterface} -j MASQUERADE
          '';
        };
        # Forgejo itself. Traefik's 443 is a Docker port (DNAT, then forwarded), let through by the raw chain.
        firewall.interfaces.${tap}.allowedTCPPorts = lib.optional fjLocal fj.port;
        # The raw table sees every packet from the VM before Docker's DNAT and before INPUT or
        # FORWARD, so no rule of the NixOS firewall or of Docker can let more through than this:
        # Forgejo (forgejoAddress), then nothing local or private, then the internet.
        firewall.extraCommands = ''
          iptables -w -t raw -N forgejo-runner-vm 2>/dev/null || true
          iptables -w -t raw -F forgejo-runner-vm
          iptables -w -t raw -D PREROUTING -i ${tap} -j forgejo-runner-vm 2>/dev/null || true
          iptables -w -t raw -I PREROUTING -i ${tap} -j forgejo-runner-vm
          iptables -w -t raw -A forgejo-runner-vm ! -s ${vmAddr} -j DROP
          iptables -w -t raw -A forgejo-runner-vm -d ${forgejoAddress} -p tcp -m multiport --dports ${
            lib.concatMapStringsSep "," toString forgejoPorts
          } -j RETURN
          iptables -w -t raw -A forgejo-runner-vm -m addrtype --dst-type LOCAL -j DROP
          ${concatMapStrings (net: ''
            iptables -w -t raw -A forgejo-runner-vm -d ${net} -j DROP
          '') blockedNets}
          ip6tables -w -t raw -D PREROUTING -i ${tap} -j DROP 2>/dev/null || true
          ip6tables -w -t raw -I PREROUTING -i ${tap} -j DROP
        '';
        firewall.extraStopCommands = ''
          iptables -w -t raw -D PREROUTING -i ${tap} -j forgejo-runner-vm 2>/dev/null || true
          ip6tables -w -t raw -D PREROUTING -i ${tap} -j DROP 2>/dev/null || true
        '';
      };

      # The only host directory the VM can write to: a RAM disk, so a job (root in the VM) can neither fill the
      # host's disk nor leave setuid binaries or device nodes there. Emptied on reboot; Alloy has shipped it by then.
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

      # The VM's journald only creates its machine-id directory in there once it has booted. Alloy's journal
      # reader does not see a directory that appears after Alloy started, which after every reboot (empty RAM
      # disk) is a race with the VM's start. So the host creates it first: tmpfiles runs before Alloy.
      systemd.tmpfiles.rules = [
        "d ${journalDir}/${
          lib.replaceStrings [ "-" ] [ "" ] config.microvm.vms.${vmName}.config.config.microvm.machineId
        } 2755 root systemd-journal -"
      ];

      environment.systemPackages = [ wipe ];
    })
  ];
}
