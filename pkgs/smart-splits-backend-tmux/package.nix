# smart-splits.nvim's tmux backend from the flake input of that name (follows upstream main). One source,
# two halves that must be installed together: the Neovim plugin (sets @pane-is-vim on its pane) and the
# tmux plugin (smart-splits.tmux, binds the keys that check it).
{
  tmuxPlugins,
  vimPlugins,
  vimUtils,
  src,
}:
let
  version = "unstable-${src.lastModifiedDate or "unknown"}";
in
{
  nvim = vimUtils.buildVimPlugin {
    pname = "smart-splits-backend-tmux";
    inherit version src;
    dependencies = [ vimPlugins.smart-splits-nvim ];
  };
  tmux = tmuxPlugins.mkTmuxPlugin {
    pluginName = "smart-splits";
    inherit version src;
    rtpFilePath = "smart-splits.tmux";
  };
}
