# VM test of the gateway (modules/server/gateway.nix): a client reaches an upstream through a listener only for the
# SNI names and ports it lists. The upstream serves any name, so a refusal is the gateway's. Also checks the log
# line in the journal. Not in `checks`. Run: `just test gateway`.
{ pkgs }:
let
  # One self-signed certificate for any name; the client skips verification (-k)
  cert = pkgs.runCommand "gateway-test-cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=test \
      -keyout $out/key.pem -out $out/cert.pem
  '';
in
pkgs.testers.runNixOSTest {
  name = "gateway";

  nodes.gw =
    { config, nodes, ... }:
    {
      imports = [ ../modules/server/gateway.nix ];
      server.gateway.listeners.lab = {
        address = config.networking.primaryIPAddress;
        interface = "eth1";
        tls.routes."ok.test" = "${nodes.up.networking.primaryIPAddress}:8444";
        tcp."2222" = "${nodes.up.networking.primaryIPAddress}:80";
        udp."5353" = "${nodes.up.networking.primaryIPAddress}:53";
      };
    };

  nodes.up = {
    services.nginx = {
      enable = true;
      virtualHosts.any = {
        default = true;
        addSSL = true; # emits the certificate directives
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
    ];
  };

  nodes.client = {
    environment.systemPackages = [ pkgs.netcat ];
  };

  testScript =
    { nodes, ... }:
    let
      gw = nodes.gw.networking.primaryIPAddress;
    in
    ''
      start_all()
      up.wait_for_unit("nginx.service")
      gw.wait_for_unit("nginx.service")
      gw.wait_for_open_port(443, "${gw}")

      # Listed name: passed through, TLS ends at the upstream
      out = client.succeed("curl -fsSk --max-time 5 --resolve ok.test:443:${gw} https://ok.test/")
      assert out.strip() == "up ok.test", out
      # Another name on the same listener: refused, although the upstream would serve it
      client.fail("curl -fsSk --max-time 5 --resolve other.test:443:${gw} https://other.test/")
      # No SNI at all (an IP): refused
      client.fail("curl -fsSk --max-time 5 https://${gw}/")
      # Plain TCP forward
      out = client.succeed("curl -fsS --max-time 5 http://${gw}:2222/")
      assert out.strip().startswith("up "), out
      # Ports not listed: closed
      client.fail("nc -z -w 3 ${gw} 80")
      client.fail("nc -z -w 3 ${gw} 8444")

      # One journal line per connection, with the SNI
      gw.wait_until_succeeds("journalctl -t nginx_gateway | grep -q 'sni=ok.test .*status=200'")
      gw.succeed("journalctl -t nginx_gateway | grep -q 'sni=other.test'")
    '';
}
