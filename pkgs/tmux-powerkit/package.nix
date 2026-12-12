# tmux-powerkit from the flake input of that name (follows upstream main), plus an Everforest "dark-hard"
# variant: upstream ships only Everforest's medium background (dark.sh). The hard one swaps the bg0-bg3 shades
# for Everforest's hard palette, the same as Neovim's `everforest_background = "hard"`; the accents are shared.
# --replace-fail: if upstream changes dark.sh, the build fails instead of shipping half a theme.
{ tmuxPlugins, src }:
tmuxPlugins.mkTmuxPlugin {
  pluginName = "tmux-powerkit";
  version = "unstable-${src.lastModifiedDate or "unknown"}";
  inherit src;
  rtpFilePath = "tmux-powerkit.tmux";
  postInstall = ''
    themes=$target/src/themes/everforest
    cp $themes/dark.sh $themes/dark-hard.sh
    substituteInPlace $themes/dark-hard.sh \
      --replace-fail "Variant: Dark" "Variant: Dark Hard" \
      --replace-fail "#2d353b" "#272e33" \
      --replace-fail "#343f44" "#2e383c" \
      --replace-fail "#3d484d" "#374145" \
      --replace-fail "#475258" "#414b50"
  '';
}
