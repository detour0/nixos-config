{
  config,
  lib,
  ...
}:
let
  cfg = config.features.networking;
in
{
  options.features.networking.enable = lib.mkEnableOption "networking";

  config = lib.mkIf cfg.enable {
    networking = {
      networkmanager.enable = true;
      nameservers = [
        "9.9.9.9" # Quad9
        "1.1.1.1" # Cloudflare
      ];
      firewall = {
        enable = lib.mkDefault true;
        logRefusedPackets = true;
      };
    };

    services.resolved = {
      enable = true;
      settings.Resolve = {
        # Global servers win over the DHCP ones (router): without this, resolved also asks every
        # default-route link. Links with their own routing domains (fritz.box, NetBird) still get theirs.
        Domains = "~.";
        LLMNR = false;
        MulticastDNS = false;
      };
    };
  };
}
