{ pkgs, ... }:
{
  programs = {
    tmux = {
      enable = true;
      mouse = true;
      baseIndex = 1;
      plugins = with pkgs.tmuxPlugins; [
        sensible
        {
          # Read when the plugin loads, so it must come before it (extraConfig below runs after the plugins)
          plugin = power-theme;
          extraConfig = "set -g @tmux_power_theme 'forest'";
        }
        yank
      ];

      extraConfig = ''
        # Shift Alt vim Keys to switch windows
        bind -n M-H previous-window
        bind -n M-L next-window

        set-option -g renumber-windows on

        # vi keys in copy mode (keyMode = "vi" would switch the command prompt to vi keys too)
        set-window-option -g mode-keys vi

        # keybindings for copying (y: tmux-yank copies to the system clipboard)
        bind-key -T copy-mode-vi v send-keys -X begin-selection
        bind-key -T copy-mode-vi C-v send-keys -X rectangle-toggle

        # Split pane in cwd
        bind '"' split-window -v -c "#{pane_current_path}"
        bind % split-window -h -c "#{pane_current_path}"
      '';
    };
  };
}
