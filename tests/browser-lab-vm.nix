# VM test of the browser-lab VM's host side (modules/server/browser-lab-vm.nix, with the gateway). As in
# forgejo-runner-vm.nix, no microVM boots: a network namespace on a veth named like the tap stands in for it.
# Checks:
#   out: crw through the gateway (TLS passthrough by SNI), another name refused, the internet allowed (and logged);
#        the host, the LAN, other private addresses and spoofed sources blocked;
#   in:  a device reaches the VM's port 22 through the gateway (host port 2222), the reply passes the VM's chain;
#   the secrets share holds the VM's two files only, owned by the agent's ids;
#   git and Nix follow the VM's git config: ssh forms of the forgejo alias go to the HTTP(S) server instead
#   (here git://, the transport differs, the rewrite is the same).
# Not in `checks`. Run: `just test browser-lab-vm`. Fake nix-secrets, except the link addresses.
{ inputs, pkgs }:
let
  pub = f: pkgs.lib.trim (builtins.readFile f);
  # The real link addresses (nix-secrets), so the test checks the rules machoke gets
  link = inputs.nix-secrets.networking.machoke.browserLab;
  inherit (link) hostAddr vmAddr;
  inet = "203.0.113.2";
  # Private, not the host's: blocked like every private range (10.0.0.0/8 here; NetBird's 100.64.0.0/10 is in the same list)
  private = "10.250.0.2";
  spoof = "198.51.100.1";
  domain = "example.test";
  cert = pkgs.runCommand "browser-lab-test-cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=test \
      -keyout $out/key.pem -out $out/cert.pem
  '';
in
pkgs.testers.runNixOSTest {
  name = "browser-lab-vm";
  node.specialArgs.inputs = inputs // {
    nix-secrets = {
      inherit domain;
      users.dt.sshPub = pub ./keys/dt.pub;
      agents.claude.name = "claude";
      networking.machoke.browserLab = link;
    };
  };

  nodes.server =
    {
      config,
      nodes,
      lib,
      ...
    }:
    {
      imports = [ ../modules/server/browser-lab-vm.nix ];
      server.browserLabVm = {
        enable = true;
        uplink = "eth1";
        inbound = {
          address = config.networking.primaryIPAddress;
          interface = "eth1";
        };
        crwKeyFile = "${pkgs.writeText "crw" "crw-test-key"}";
        forgejoTokenFile = "${pkgs.writeText "token" "forgejo-test-token"}";
      };
      # "schiggi": Traefik's frontend-gateway entrypoint on the lan node
      server.gateway.listeners.browser-lab.tls.routes."crw.${domain}" =
        "${nodes.lan.networking.primaryIPAddress}:8444";
      # The namespace replaces the VM: no guest is built or started
      microvm.host.enable = lib.mkForce false;
      environment.systemPackages = [ pkgs.netcat ];
    };

  nodes.lan = {
    services.nginx = {
      enable = true;
      virtualHosts.any = {
        default = true;
        addSSL = true;
        listen = [
          {
            addr = "0.0.0.0";
            port = 8444;
            ssl = true;
          }
          {
            addr = "0.0.0.0";
            port = 80;
          }
        ];
        sslCertificate = "${cert}/cert.pem";
        sslCertificateKey = "${cert}/key.pem";
        locations."/".return = "200 'up $host'";
      };
    };
    networking.firewall.allowedTCPPorts = [
      80
      8444
      9418 # git daemon
    ];
    environment.systemPackages = [ pkgs.git ];
  };

  # A device of the user's (NetBird)
  nodes.client = { };

  # Git and Nix with the VM's git config
  nodes.gitclient =
    { nodes, ... }:
    {
      programs.git = {
        enable = true;
        config = import ../modules/server/browser-lab-git.nix {
          url = "git://git.${domain}/";
          tokenFile = "/dev/null";
          user = "browser-lab";
          email = "browser-lab@noreply.${domain}";
        };
      };
      networking.hosts.${nodes.lan.networking.primaryIPAddress} = [ "git.${domain}" ];
      nix.settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        flake-registry = "";
      };
    };

  testScript =
    { nodes, ... }:
    let
      srv = nodes.server.networking.primaryIPAddress;
      lan = nodes.lan.networking.primaryIPAddress;
      nc = "${pkgs.netcat}/bin/nc";
      py = "${pkgs.python3}/bin/python3";
    in
    ''
      start_all()
      lan.wait_for_unit("nginx.service")
      lan.succeed("ip addr add ${inet}/24 dev eth1", "ip addr add ${private}/32 dev eth1")
      server.wait_for_unit("nginx.service")
      server.wait_for_unit("firewall.service")

      server.succeed(
          "ip route add ${inet}/32 dev eth1",
          "ip route add ${private}/32 dev eth1",
          "ip netns add vm",
          "ip link add vm-browser-lab type veth peer name eth0 netns vm",
          "ip addr add ${hostAddr}/30 dev vm-browser-lab",
          "ip link set vm-browser-lab up",
          "ip -n vm link set lo up",
          "ip -n vm addr add ${vmAddr}/30 dev eth0",
          "ip -n vm link set eth0 up",
          "ip -n vm route add default via ${hostAddr}",
      )
      vm = "ip netns exec vm "

      # Sanity: the targets exist, seen from the host
      server.succeed("curl -fsS --max-time 5 http://${inet}/")
      server.succeed("curl -fsS --max-time 5 http://${private}/")

      # Out, allowed: crw through the gateway; the internet
      out = server.succeed(vm + "curl -fsSk --max-time 5 --resolve crw.${domain}:443:${hostAddr} https://crw.${domain}/")
      assert out.strip() == "up crw.${domain}", out
      server.succeed(vm + "curl -fsS --max-time 5 http://${inet}/")
      server.wait_until_succeeds("journalctl -k | grep -q 'browser-lab-vm new: .*DST=${inet}'")

      # Out, blocked: another name through the gateway, the host's other ports, the LAN, NetBird addresses
      server.fail(vm + "curl -fsSk --max-time 5 --resolve nextcloud.${domain}:443:${hostAddr} https://nextcloud.${domain}/")
      server.fail(vm + "${nc} -z -w 3 ${hostAddr} 22")
      server.fail(vm + "${nc} -z -w 3 ${srv} 22")
      server.fail(vm + "${nc} -z -w 3 ${srv} 2222")
      server.fail(vm + "curl -fsS --max-time 3 http://${lan}/")
      server.fail(vm + "curl -fsS --max-time 3 http://${private}/")
      server.fail(vm + "curl -fsSk --max-time 3 https://${lan}:8444/")

      # Out, blocked: a source the VM does not own
      server.succeed("ip -n vm addr add ${spoof}/32 dev eth0")
      server.fail(vm + "${nc} -z -w 3 -s ${spoof} ${inet} 80")

      # In: a device reaches the VM's port 22 through the gateway (host port 2222), and the reply gets back
      server.succeed("systemd-run --unit fake-sshd ip netns exec vm ${py} -m http.server 22 --bind ${vmAddr}")
      server.wait_until_succeeds(vm + "${nc} -z ${vmAddr} 22")
      client.succeed("curl -fsS --max-time 5 http://${srv}:2222/ >/dev/null")

      # The secrets share: exactly the VM's two files, owned by the agent (2000), unreadable for others
      server.succeed("systemctl start browser-lab-secrets.service")
      out = server.succeed("ls -A /run/browser-lab-secrets")
      assert out.split() == ["crw_key", "forgejo_token"], out
      out = server.succeed("stat -c '%u:%g %a' /run/browser-lab-secrets /run/browser-lab-secrets/crw_key")
      assert out.split() == ["2000:2000", "500", "2000:2000", "400"], out
      server.succeed("grep -qx crw-test-key /run/browser-lab-secrets/crw_key")

      # Git and Nix: the forgejo alias goes to the server in the VM's git config
      lan.succeed(
          "mkdir -p /srv/git/homelab /tmp/src",
          "cd /tmp/src && git init -q -b main && echo '{ outputs = _: { ok = true; }; }' > flake.nix"
          + " && git add flake.nix && git -c user.name=t -c user.email=t@t commit -q -m init",
          "git clone -q --bare /tmp/src /srv/git/homelab/templates.git",
          "systemd-run --unit git-daemon ${pkgs.git}/bin/git daemon --export-all --reuseaddr --base-path=/srv/git /srv/git",
      )
      lan.wait_for_open_port(9418)
      gitclient.succeed("git clone -q forgejo@forgejo:homelab/templates.git /tmp/c1")
      gitclient.succeed("git clone -q ssh://forgejo/homelab/templates.git /tmp/c2")
      out = gitclient.succeed("nix eval --raw 'git+ssh://forgejo/homelab/templates.git#ok' --apply 'x: if x then \"yes\" else \"no\"'")
      assert out.strip() == "yes", out
    '';
}
