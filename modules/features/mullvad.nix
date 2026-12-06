{
  config,
  lib,
  pkgs,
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
      # The default package is the CLI only; this one has the GUI
      mullvad-vpn.package = pkgs.mullvad-vpn;
    };
  };
}
