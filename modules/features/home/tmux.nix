{ inputs, pkgs, ... }:
let
  powerkit = pkgs.callPackage ../../../pkgs/tmux-powerkit/package.nix { src = inputs.tmux-powerkit; };
  inherit (pkgs) fd fzf sesh;
  # Its first start copies init.example.tmux out of the store, so read-only, and every menu build after
  # that fails to overwrite it (Permission denied): the menu never gets bound. Make the copy writable.
  which-key = pkgs.tmuxPlugins.tmux-which-key.overrideAttrs (old: {
    postPatch = old.postPatch + ''
      substituteInPlace plugin.sh.tmux --replace-fail \
        'cp "$plugin_dir/init.example.tmux" "$init_file"' \
        'cp "$plugin_dir/init.example.tmux" "$init_file" && chmod u+w "$init_file"'
    '';
  });
  # Its Neovim half is in nvim/default.nix
  smart-splits =
    (pkgs.callPackage ../../../pkgs/smart-splits-backend-tmux/package.nix {
      src = inputs.smart-splits-backend-tmux;
    }).tmux;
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
        {
          # Alt+hjkl moves between tmux panes and Neovim windows, Alt+arrows resizes (keys in nvim's smart-splits.lua)
          plugin = smart-splits;
          extraConfig = ''
            set -g @smart-splits_at_edge 'wrap'
            set -g @smart-splits_move_left_key 'M-h'
            set -g @smart-splits_move_down_key 'M-j'
            set -g @smart-splits_move_up_key 'M-k'
            set -g @smart-splits_move_right_key 'M-l'
            set -g @smart-splits_resize_left_key 'M-Left'
            set -g @smart-splits_resize_down_key 'M-Down'
            set -g @smart-splits_resize_up_key 'M-Up'
            set -g @smart-splits_resize_right_key 'M-Right'
          '';
        }
        # prefix Tab: fuzzy-pick a word, path or URL from the pane (scrollback included), copy or insert it
        extrakto
        {
          # prefix C-s saves the sessions, prefix C-r restores them. Neovim comes back from the
          # Session.vim that vim-obsession keeps (:Obsess). Home-manager's nvim is a wrapper whose command
          # line is a store path, so match any command containing nvim and restore it as plain nvim.
          plugin = resurrect;
          extraConfig = ''
            set -g @resurrect-strategy-nvim 'session'
            set -g @resurrect-processes '"~nvim->nvim"'
            set -g @resurrect-capture-pane-contents 'on'
            # Without it, resurrect creates ~/.tmux/resurrect
            set -g @resurrect-dir '~/.local/share/tmux/resurrect'
          '';
        }
        {
          # prefix Space: a menu of tmux commands. Its config.yaml comes from Nix (xdg.configFile below);
          # with XDG on, the plugin builds its menu into ~/.local/share instead of its read-only store directory.
          plugin = which-key;
          extraConfig = "set -g @tmux-which-key-xdg-enable 1";
        }
        {
          # Last: it hooks its autosave (every 15 minutes) into status-right, which the theme sets.
          # Restores the last save when the tmux server starts.
          plugin = continuum;
          extraConfig = "set -g @continuum-restore 'on'";
        }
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

        # Resize the pane, repeatable
        bind -r H resize-pane -L 3
        bind -r J resize-pane -D 3
        bind -r K resize-pane -U 3
        bind -r L resize-pane -R 3

        # prefix T: pick a session, an existing tmux session, a sesh config, a zoxide dir, or (^f) a
        # directory under ~/workspace (worktrees included); sesh opens or attaches it
        bind-key T run-shell "${sesh}/bin/sesh connect \"$(
          ${sesh}/bin/sesh list --icons | ${fzf}/bin/fzf --tmux 80%,70% \
            --no-sort --ansi --border-label ' sesh ' --prompt '⚡  ' \
            --header '  ^a all ^t tmux ^g configs ^x zoxide ^d tmux kill ^f find' \
            --bind 'tab:down,btab:up' \
            --bind 'ctrl-a:change-prompt(⚡  )+reload(${sesh}/bin/sesh list --icons)' \
            --bind 'ctrl-t:change-prompt(🪟  )+reload(${sesh}/bin/sesh list --icons -t)' \
            --bind 'ctrl-g:change-prompt(⚙️  )+reload(${sesh}/bin/sesh list --icons -c)' \
            --bind 'ctrl-x:change-prompt(📁  )+reload(${sesh}/bin/sesh list --icons -z)' \
            --bind 'ctrl-f:change-prompt(🔎  )+reload(${fd}/bin/fd -H -d 3 -t d -E .git . ~/workspace)' \
            --bind 'ctrl-d:execute(tmux kill-session -t {2..})+change-prompt(⚡  )+reload(${sesh}/bin/sesh list --icons)' \
            --preview-window 'right:55%' \
            --preview '${sesh}/bin/sesh preview {}'
        )\""

        # Move the current window left or right, repeatable
        bind -r < swap-window -d -t -1
        bind -r > swap-window -d -t +1
      '';
    };
  };

  # Upstream's example menu, with its reload entry pointed at home-manager's tmux.conf
  xdg.configFile."tmux/plugins/tmux-which-key/config.yaml".source =
    pkgs.runCommand "tmux-which-key-config.yaml" { }
      ''
        substitute ${which-key}/share/tmux-plugins/tmux-which-key/config.example.yaml $out \
          --replace-fail 'source-file $HOME/.tmux.conf' 'source-file $HOME/.config/tmux/tmux.conf'
      '';

  # sesh records the directories it opens in zoxide (no zoxide shell hook: cd stays as it is)
  home.packages = [
    pkgs.sesh
    pkgs.zoxide
  ];
}
