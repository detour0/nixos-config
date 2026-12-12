-- :Obsess keeps a Session.vim in the current directory up to date (:Obsess! stops). tmux-resurrect
-- reopens Neovim from it (@resurrect-strategy-nvim 'session' in tmux.nix). Not lazy: a Session.vim
-- sourced at start (nvim -S) carries on tracking only if the plugin is already there.
return {
	{ "vim-obsession", dev = true, lazy = false },
}
