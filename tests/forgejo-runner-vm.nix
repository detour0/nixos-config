# VM test of the network filter of a vm = true runner (modules/server/forgejo-runner-vm.nix). No microVM
# boots: a network namespace on a veth named like the tap stands in for it, with the VM's address, so the
# host's real rules (raw chain, NAT, firewall, Docker's) see the same packets. Checks: Forgejo is reachable,
# the "internet" (a TEST-NET address on the lan node) is too; the host, the LAN and spoofed sources are not.
# Not in `checks`. Run: `just test forgejo-runner-vm`. Fake nix-secrets.
{ inputs, pkgs }:
let
  pub = f: pkgs.lib.trim (builtins.readFile f);
  hostAddr = "10.250.0.1";
  vmAddr = "10.250.0.2";
  inet = "203.0.113.2";
  spoof = "198.51.100.1"; # a source address the VM does not own
in
pkgs.testers.runNixOSTest {
  name = "forgejo-runner-vm";
  node.specialArgs.inputs = inputs // {
    nix-secrets = {
      domain = "example.test";
      users.dt = {
        name = "dt";
        email.private = "dt@example.test";
        sshPub = pub ./keys/dt.pub;
      };
      agents.claude = {
        name = "claude";
        sshPub = pub ./keys/claude.pub;
      };
      server.rootForgejoPub = pub ./keys/hand.pub;
    };
  };

  nodes.server =
    { config, ... }:
    {
      imports = [
        ../modules/system/bootstrap.nix
        ../modules/server/forgejo.nix
        ../modules/server/forgejo-runner.nix
      ];
      server.forgejo = {
        enable = true;
        listenAddress = config.networking.primaryIPAddress;
        sshDomain = "localhost";
      };
      server.forgejoRunners.ci = {
        id = "039361bc1d782ac5";
        vm = true;
      };
      server.forgejoRunnerVm.uplink = "eth1";
      # The namespace replaces the VM: no guest is built or started
      microvm.host.enable = false;
      virtualisation.docker.enable = true;
      services.openssh.enable = true;
      virtualisation.memorySize = 2048;
    };

  nodes.lan = {
    services.nginx = {
      enable = true;
      virtualHosts.lan.locations."/".return = "200 ok";
    };
    networking.firewall.allowedTCPPorts = [ 80 ];
    environment.systemPackages = [ pkgs.netcat ];
  };

  testScript =
    { nodes, ... }:
    let
      srv = nodes.server.networking.primaryIPAddress;
      lan = nodes.lan.networking.primaryIPAddress;
      fjPort = toString nodes.server.server.forgejo.port;
      nc = "${pkgs.netcat}/bin/nc";
    in
    ''
      start_all()
      lan.wait_for_unit("nginx.service")
      lan.succeed("ip addr add ${inet}/24 dev eth1")
      server.wait_for_unit("forgejo.service")
      server.wait_until_succeeds("curl -fsS http://${srv}:${fjPort}/api/healthz")
      # On schiggi dockerd always runs; its rules (FORWARD, raw) must not change the result
      server.succeed("systemctl start docker.service")
      # The VM's runner registers through the host's units, with the secret in its own directory
      server.succeed("systemctl start forgejo-runner-ci-register.service")
      server.succeed("test -s /var/lib/forgejo-runner-secrets/vm-ci/secret")

      server.succeed(
          "ip route add ${inet}/32 dev eth1",
          "ip netns add vm",
          "ip link add vm-ci type veth peer name eth0 netns vm",
          "ip addr add ${hostAddr}/30 dev vm-ci",
          "ip link set vm-ci up",
          "ip -n vm link set lo up",
          "ip -n vm addr add ${vmAddr}/30 dev eth0",
          "ip -n vm link set eth0 up",
          "ip -n vm route add default via ${hostAddr}",
      )
      vm = "ip netns exec vm "

      # Sanity: the listeners exist, seen from outside the VM
      server.succeed("curl -fsS --max-time 5 http://${inet}/")
      lan.succeed("nc -z -w 5 ${srv} 22")

      # Allowed: Forgejo, the internet (NATed out of the uplink)
      server.succeed(vm + "curl -fsS --max-time 5 http://${srv}:${fjPort}/api/healthz")
      server.succeed(vm + "curl -fsS --max-time 5 http://${inet}/")

      # Blocked: other ports of the host on any of its addresses, and the LAN
      server.fail(vm + "${nc} -z -w 3 ${srv} 22")
      server.fail(vm + "${nc} -z -w 3 ${hostAddr} 22")
      server.fail(vm + "curl -fsS --max-time 3 http://${lan}/")

      # Blocked: a source other than the VM's address, even to an allowed destination
      server.succeed("ip -n vm addr add ${spoof}/32 dev eth0")
      server.fail(vm + "${nc} -z -w 3 -s ${spoof} ${inet} 80")
      # ... dropped by the raw chain itself, not later by routing
      out = server.succeed("iptables -w -t raw -L forgejo-runner-vm -v -n -x | grep '!${vmAddr}'")
      assert out.split()[0] != "0", out
      server.succeed(vm + "${nc} -z -w 3 -s ${vmAddr} ${inet} 80")
    '';
}
