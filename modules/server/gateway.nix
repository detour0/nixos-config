# The gateway (server.gateway): nginx `stream` as the door for non-internet services, one listener per address.
# Each listener has its own allowlist; anything not listed is refused.
#   tls: TLS passthrough by SNI (ssl_preread). An unknown name goes to a closed port (connection refused).
#        The upstream must itself serve only those names (schiggi's Traefik: the frontend-gateway entrypoint):
#        the HTTP Host header inside the stream is out of nginx's sight.
#   tcp/udp: a plain port forward, e.g. from the NetBird IP into a microVM.
# Logs: one line per connection (client, SNI, upstream, bytes, status) in the journal, tag nginx_gateway.
# Plan and later steps (observability proxy, Postgres, RustFS): home repo notes/gateway-plan.md.
{ config, lib, ... }:
let
  inherit (lib)
    attrNames
    concatLists
    concatMapStrings
    concatStrings
    mapAttrsToList
    mkIf
    mkOption
    optional
    optionalString
    replaceStrings
    types
    ;
  cfg = config.server.gateway;
  listeners = mapAttrsToList (name: l: l // { inherit name; }) cfg.listeners;
  # Nothing listens there: refused names end in "connection refused"
  closed = "127.0.0.1:1";
  varName = l: "gateway_" + replaceStrings [ "-" ] [ "_" ] l.name;

  tlsServer =
    l:
    optionalString (l.tls.routes != { }) ''
      map ${"$"}ssl_preread_server_name ${"$"}${varName l} {
        default ${closed};
      ${concatStrings (mapAttrsToList (n: u: "  \"${n}\" ${u};\n") l.tls.routes)}}
      server {
        listen ${l.address}:${toString l.tls.port};
        ssl_preread on;
        proxy_pass ${"$"}${varName l};
      }
    '';
  portServers =
    proto: l:
    concatStrings (
      mapAttrsToList (port: upstream: ''
        server {
          listen ${l.address}:${port}${optionalString (proto == "udp") " udp"};
          proxy_pass ${upstream};
        }
      '') l.${proto}
    );

  tcpPorts = l: optional (l.tls.routes != { }) l.tls.port ++ map lib.toInt (attrNames l.tcp);
  udpPorts = l: map lib.toInt (attrNames l.udp);

  listenerType = types.submodule {
    options = {
      address = mkOption {
        type = types.str;
        description = "Address nginx listens on; it may come up after nginx (ip_nonlocal_bind).";
      };
      interface = mkOption {
        type = types.str;
        description = "The listener's ports open in the NixOS firewall on this interface only.";
      };
      tls = {
        port = mkOption {
          type = types.port;
          default = 443;
        };
        routes = mkOption {
          type = types.attrsOf types.str;
          default = { };
          example = {
            "git.example.org" = "192.0.2.1:8444";
          };
          description = "SNI hostname -> upstream address:port. Unknown names are refused.";
        };
      };
      tcp = mkOption {
        type = types.attrsOf types.str;
        default = { };
        example = {
          "2222" = "192.0.2.10:22";
        };
        description = "Listening port (a string) -> upstream address:port.";
      };
      udp = mkOption {
        type = types.attrsOf types.str;
        default = { };
        description = "Like tcp, for UDP.";
      };
    };
  };
in
{
  options.server.gateway.listeners = mkOption {
    type = types.attrsOf listenerType;
    default = { };
    description = "Gateway listeners by name, each its own allowlist.";
  };

  config = mkIf (cfg.listeners != { }) {
    services.nginx = {
      enable = true;
      streamConfig = ''
        log_format gateway '$remote_addr $protocol $server_addr:$server_port sni=$ssl_preread_server_name '
                           'upstream=$upstream_addr status=$status sent=$bytes_sent received=$bytes_received '
                           'time=$session_time';
        # Not /dev/log: the nginx unit has a private /dev
        access_log syslog:server=unix:/run/systemd/journal/dev-log,tag=nginx_gateway,nohostname gateway;
      ''
      + concatMapStrings (l: tlsServer l + portServers "tcp" l + portServers "udp" l) listeners;
    };

    # Listener addresses that come up after nginx (a VM's tap, NetBird)
    boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = lib.mkDefault 1;

    networking.firewall.interfaces = lib.mkMerge (
      map (l: {
        ${l.interface} = {
          allowedTCPPorts = tcpPorts l;
          allowedUDPPorts = udpPorts l;
        };
      }) listeners
    );

    assertions = [
      {
        assertion =
          let
            ports = concatLists (map (l: map (p: "${l.address}:${toString p}") (tcpPorts l)) listeners);
          in
          lib.length ports == lib.length (lib.unique ports);
        message = "server.gateway: two listeners use the same address and TCP port.";
      }
    ];
  };
}
