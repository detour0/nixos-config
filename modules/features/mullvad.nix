{
  config,
  lib,
  ...
}:
let
  cfg = config.features.mullvad;
in
{
  options.features.mullvad.enable = lib.mkEnableOption "mullvad vpn";

  config = lib.mkIf cfg.enable {
    # Mullvad hands its DNS to systemd-resolved (enabled in features/networking.nix)
    assertions = [
      {
        assertion = config.services.resolved.enable;
        message = "features.mullvad needs services.resolved.enable (features.networking)";
      }
    ];

    services = {
      mullvad-vpn.enable = true;
      # The default package is the daemon and CLI only; the GUI is separate since 26.11
      mullvad-vpn.gui.enable = true;
    };
  };
}
