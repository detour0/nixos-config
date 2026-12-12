# Automatic garbage collection of the Nix store (machine.gc), on for every host.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.machine.gc;
  gib = 1024 * 1024 * 1024;

  # Deleted generations leave their boot entries behind, pointing at store paths that are gone: write them anew.
  # switch-to-configuration does not wait for its lock (/run/nixos/switch-to-configuration.lock) but fails at once,
  # so a deploy running at the same time makes it fail: retry.
  rewriteBootEntries = pkgs.writeShellScript "nh-clean-boot-entries" ''
    for attempt in 1 2 3 4; do
      /nix/var/nix/profiles/system/bin/switch-to-configuration boot && exit 0
      if [ "$attempt" -lt 4 ]; then
        echo "switch-to-configuration boot failed (attempt $attempt of 4), retrying in 30 s" >&2
        sleep 30
      fi
    done
    exit 1
  '';
in
{
  options.machine.gc = {
    enable =
      mkEnableOption "automatic GC of the Nix store (clean, store optimisation, GC during builds)"
      // {
        default = true;
      };

    keep = mkOption {
      type = types.ints.positive;
      default = 3;
      description = "Generations every profile keeps at least (system and each user's home-manager).";
    };

    keepSince = mkOption {
      type = types.singleLineStr;
      default = "7d";
      description = "Generations newer than this are kept too (nh --keep-since).";
    };

    dates = mkOption {
      type = types.singleLineStr;
      default = "weekly";
      description = "When the clean runs (systemd.time).";
    };

    minFree = mkOption {
      type = types.ints.unsigned;
      default = 5 * gib;
      description = "Bytes: a build that leaves less free space than this starts collecting garbage (nix min-free).";
    };

    maxFree = mkOption {
      type = types.ints.unsigned;
      default = 20 * gib;
      description = "Bytes: GC during a build stops once this much space is free (nix max-free).";
    };
  };

  config = mkIf cfg.enable {
    # nh replaces nix.gc, which stays off (nh warns when both are on).
    programs.nh.clean = {
      enable = true;
      inherit (cfg) dates;
      # --no-gcroots: leave GC roots alone (nix-direnv shells, result links)
      extraArgs = "--keep ${toString cfg.keep} --keep-since ${cfg.keepSince} --no-gcroots";
    };
    # Persistent = true comes from the nh module
    systemd.timers.nh-clean.timerConfig.RandomizedDelaySec = "1h";
    # Only runs when the clean succeeded (oneshot)
    systemd.services.nh-clean.serviceConfig.ExecStartPost = "${rewriteBootEntries}";

    # Hardlink identical files, weekly and apart from the clean. No auto-optimise-store: it slows every build.
    nix.optimise = {
      automatic = true;
      dates = [ "Wed 03:45" ];
      randomizedDelaySec = "1h";
      persistent = true;
    };

    nix.settings = {
      min-free = cfg.minFree;
      max-free = cfg.maxFree;
    };
  };
}
