{
  config,
  lib,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  inherit (lib) mkIf mkProfileHome mkProfileOptions;
  cfg = config.profile.media;

  # 15.0.0, newer than any nixpkgs; drop for pkgs.tauon once nixpkgs ships 15.x.
  tauon = pkgs.callPackage ../../pkgs/tauon/package.nix { };

  # Tauon's default keymap with a few changes. Tauon only reads input.txt (no defaults behind it),
  # so start from the template the package ships and swap lines, failing the build if one is gone.
  tauonKeymap = pkgs.runCommand "tauon-input.txt" { } ''
    template=$(find ${tauon} -path '*/tauon/templates/input.txt' | head -n1)
    cat > drop <<'EOF'
    random-track-start /
    quick-find \
    quick-find F Ctrl
    info-playing P Ctrl
    EOF
    while read -r line; do
      grep -qxF "$line" "$template" || { echo "tauon template lacks: $line" >&2; exit 1; }
    done < drop
    grep -vxFf drop "$template" > $out
    cat >> $out <<'EOF'

    # nixos-config overrides
    quick-find /
    random-track-start \
    global-search F Ctrl
    cycle-playlist-right J Ctrl
    cycle-playlist-left K Ctrl
    advance N Ctrl
    previous P Ctrl
    add-to-queue N Ctrl Shift
    EOF
  '';
in
{
  options.profile.media = mkProfileOptions config "media profile" { };

  config = mkIf cfg.enable (
    mkProfileHome cfg {
      home.packages = with pkgs; [
        scrcpy
        obs-studio
        yt-dlp
        mpv
        # Jellyfin music client (unstable: 0.22, Wayland built in)
        pkgsUnstable.supersonic
        # keyboard-friendlier Jellyfin client, native (SDL)
        tauon
      ];

      # Tauon copies its template here on first start; force replaces that copy. Since 15.0.0 it lives in the
      # config dir (Tauon moves an old one from ~/.local/share/TauonMusicBox, unless this one is already there).
      xdg.configFile."TauonMusicBox/input.txt" = {
        source = tauonKeymap;
        force = true;
      };
    }
  );
}
