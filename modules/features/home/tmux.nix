{ inputs, pkgs, ... }:
let
  powerkit = pkgs.callPackage ../../../pkgs/tmux-powerkit/package.nix { src = inputs.tmux-powerkit; };
in
{
  programs = {
    tmux = {
      enable = true;
      shell = "${pkgs.zsh}/bin/zsh";
      terminal = "tmux-256color";
      mouse = true;
      baseIndex = 1;
      escapeTime = 10;
      focusEvents = true;
      historyLimit = 50000;
      plugins = with pkgs.tmuxPlugins; [
        sensible
        {
          # Plugin options are read when the plugin loads, so they go in its own extraConfig
          # (the extraConfig below runs after the plugins)
          plugin = powerkit;
          extraConfig = ''
            set -g @powerkit_theme 'everforest'
            set -g @powerkit_theme_variant 'dark-hard'
            set -g @powerkit_plugins 'git,hostname,ssh'
          '';
        }
        yank
      ];

      extraConfig = ''
        # True colour in WezTerm (TERM xterm-256color or wezterm) and Ghostty (xterm-ghostty)
        set -as terminal-features ",xterm*:RGB,wezterm*:RGB"
        # Copy through the terminal (OSC 52), also over ssh
        set -g set-clipboard on
        # Escape sequences of programs inside tmux reach the terminal (images, e.g. snacks.nvim)
        set -g allow-passthrough on
        # Modified keys (Ctrl+Enter, Ctrl+Backspace, ...) for programs that ask for them
        set -g extended-keys on

        # Shift Alt vim Keys to switch windows
        bind -n M-H previous-window
        bind -n M-L next-window

        set-option -g renumber-windows on

        # vi keys in copy mode (keyMode = "vi" would switch the command prompt to vi keys too)
        set-window-option -g mode-keys vi

        # keybindings for copying (y: tmux-yank copies to the system clipboard)
        bind-key -T copy-mode-vi v send-keys -X begin-selection
        bind-key -T copy-mode-vi C-v send-keys -X rectangle-toggle

        # Split pane in cwd: | and - next to the defaults " and %
        bind '"' split-window -v -c "#{pane_current_path}"
        bind % split-window -h -c "#{pane_current_path}"
        bind | split-window -h -c "#{pane_current_path}"
        bind - split-window -v -c "#{pane_current_path}"

        # Move the current window left or right, repeatable
        bind -r < swap-window -d -t -1
        bind -r > swap-window -d -t +1
      '';
    };
  };
}
