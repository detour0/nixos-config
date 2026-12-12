# VM test of a runner split across two hosts (modules/server/forgejo-runner.nix, mode "register" and "run"):
# the forgejo node registers it with the shared secret; on the runner node the VM's network filter lets it reach
# Forgejo's host only on 443 (Traefik), NATed out of forgejoInterface so the other side sees the runner host,
# and the internet out of the uplink; nothing else. As in forgejo-runner-vm.nix, a network namespace on a veth
# named like the tap stands in for the VM, and nginx on 443 for Traefik.
# vlan 1: runner and internet, vlan 2: runner and Forgejo (NetBird on the real hosts).
# Not in `checks`. Run: `just test forgejo-runner-remote`. Fake nix-secrets, fake runner secret.
{ inputs, pkgs }:
let
  pub = f: pkgs.lib.trim (builtins.readFile f);
  id = "15e7d0404feb793e";
  # Shared runner secret: the id, then 24 hex characters (a test value, not a secret)
  secret = id + "0123456789abcdef01234567";
  hostAddr = "10.250.0.1";
  vmAddr = "10.250.0.2";
  inet = "203.0.113.2";
  runner = {
    inherit id;
    scope = "";
    secret = "/etc/forgejo-runner-secret";
  };
in
pkgs.testers.runNixOSTest {
  name = "forgejo-runner-remote";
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

  nodes.forgejo =
    { config, ... }:
    {
      imports = [
        ../modules/system/bootstrap.nix
        ../modules/server/forgejo.nix
        ../modules/server/forgejo-runner.nix
      ];
      virtualisation.vlans = [ 2 ];
      server.forgejo = {
        enable = true;
        listenAddress = config.networking.primaryIPAddress;
        sshDomain = "localhost";
      };
      server.forgejoRunners.nix = runner // {
        mode = "register";
      };
      environment.etc."forgejo-runner-secret".text = secret;
      # Stands in for Traefik; logs who connects
      services.nginx = {
        enable = true;
        virtualHosts.traefik = {
          listen = [
            {
              addr = "0.0.0.0";
              port = 443;
            }
          ];
          locations."/".return = "200 ok";
        };
      };
      services.openssh.enable = true;
      networking.firewall.allowedTCPPorts = [ 443 ];
      virtualisation.memorySize = 2048;
    };

  nodes.runner =
    { nodes, ... }:
    {
      imports = [ ../modules/server/forgejo-runner.nix ];
      virtualisation.vlans = [
        1
        2
      ];
      server.forgejoRunners.nix = runner // {
        mode = "run";
        vm = true;
      };
      environment.etc."forgejo-runner-secret".text = secret;
      server.forgejoRunnerVm = {
        uplink = "eth1";
        forgejoAddress = nodes.forgejo.networking.primaryIPAddress;
        forgejoInterface = "eth2";
      };
      # The namespace replaces the VM: no guest is built or started
      microvm.host.enable = false;
      services.openssh.enable = true;
    };

  nodes.inet = {
    virtualisation.vlans = [ 1 ];
    services.nginx = {
      enable = true;
      virtualHosts.inet.locations."/".return = "200 ok";
    };
    networking.firewall.allowedTCPPorts = [ 80 ];
  };

  testScript =
    { nodes, ... }:
    let
      fj = nodes.forgejo.networking.primaryIPAddress;
      inetLan = nodes.inet.networking.primaryIPAddress;
      runnerLan2 = (pkgs.lib.head nodes.runner.networking.interfaces.eth2.ipv4.addresses).address;
      nc = "${pkgs.netcat}/bin/nc";
    in
    ''
      start_all()

      # The Forgejo side registers the runner with the shared secret
      forgejo.wait_for_unit("forgejo.service")
      forgejo.wait_for_unit("forgejo-runner-nix-register.service")
      forgejo.wait_for_unit("nginx.service")
      inet.wait_for_unit("nginx.service")

      # A rerun of the register unit (e.g. a switch that changes its unit file) keeps the labels the runner
      # declared: set them as Declare would, register again, they must still be there
      psql = "runuser -u forgejo -- psql -X -qtA -d forgejo -c "
      forgejo.succeed(psql + "\"UPDATE action_runner SET agent_labels = '[\\\"nix\\\",\\\"docker\\\"]' WHERE name = 'nix'\"")
      forgejo.succeed("systemctl restart forgejo-runner-nix-register.service")
      labels = forgejo.succeed(psql + "\"SELECT agent_labels FROM action_runner WHERE name = 'nix'\"").strip()
      assert labels == '["nix","docker"]', f"register dropped the declared labels: {labels}"
      inet.succeed("ip addr add ${inet}/24 dev eth1")

      # The runner side has no register unit; it copies the secret for the VM's share
      runner.fail("systemctl cat forgejo-runner-nix-register.service")
      runner.succeed("systemctl start forgejo-runner-nix-secret.service")
      runner.succeed("cmp /etc/forgejo-runner-secret /var/lib/forgejo-runner-secrets/vm-nix/secret")

      runner.succeed(
          "ip route add ${inet}/32 dev eth1",
          "ip netns add vm",
          "ip link add vm-nix type veth peer name eth0 netns vm",
          "ip addr add ${hostAddr}/30 dev vm-nix",
          "ip link set vm-nix up",
          "ip -n vm link set lo up",
          "ip -n vm addr add ${vmAddr}/30 dev eth0",
          "ip -n vm link set eth0 up",
          "ip -n vm route add default via ${hostAddr}",
      )
      vm = "ip netns exec vm "

      # Sanity: the listeners exist, seen from the runner host itself
      runner.succeed("${nc} -z -w 5 ${fj} 22")
      runner.succeed("curl -fsS --max-time 5 http://${inetLan}/")

      # Allowed: Traefik on Forgejo's host, NATed: the forgejo node sees the runner host, not the VM (it has no
      # route back to the VM anyway); and the internet
      runner.succeed(vm + "curl -fsS --max-time 5 http://${fj}:443/")
      forgejo.succeed("grep -q '^${runnerLan2} ' /var/log/nginx/access.log")
      runner.succeed(vm + "curl -fsS --max-time 5 http://${inet}/")

      # Blocked: Forgejo's host on other ports, the runner host, other private addresses
      runner.fail(vm + "${nc} -z -w 3 ${fj} 22")
      runner.fail(vm + "${nc} -z -w 3 ${hostAddr} 22")
      runner.fail(vm + "curl -fsS --max-time 3 http://${inetLan}/")
    '';
}
