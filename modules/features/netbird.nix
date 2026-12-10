{
  lib,
  config,
  pkgsUnstable,
  ...
}:
let
  cfg = config.features.netbird;
in
{
  options.features.netbird = {
    enable = lib.mkEnableOption "the NetBird client wt0";

    # Logs in with it (netbird-wt0-login) whenever the daemon reports NeedsLogin; joined hosts are left alone
    setupKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Path to the file containing the setup key.";
      example = "/etc/netbird/setup-key";
    };
  };

  config = lib.mkIf cfg.enable {
    # Services bind the NetBird IP (Forgejo, Grafana, exporters, OpenBao, Postgres, the observability proxy). At boot
    # they can start before the interface has its address: allow binding an address that isn't up yet; the socket
    # works as soon as the interface gets it.
    boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

    services.netbird = {
      package = pkgsUnstable.netbird;
      # Daemon only; the module would add a UI and menu entry on any machine with a desktop session.
      ui.enable = false;
      clients.wt0 = {
        # WireGuard listen port
        port = 51821;
        # Ports for direct connections without a relay
        openFirewall = true;
        # Ports on the client's own interface
        openInternalFirewall = true;
        login = lib.mkIf (cfg.setupKeyFile != null) {
          enable = true;
          inherit (cfg) setupKeyFile;
        };
      };
    };
  };
}
