-- One set of keys for Neovim windows and tmux panes. The tmux half (smart-splits.tmux, tmux.nix) binds the
-- same keys and hands them to Neovim while @pane-is-vim is set on the pane, which the backend does when it loads.
-- So no lazy loading: until then tmux would take the keys.
local function ss(fn)
	return function()
		require("smart-splits")[fn]()
	end
end

return {
	"smart-splits.nvim",
	dev = true,
	lazy = false,
	dependencies = {
		{ "smart-splits-backend-tmux", dev = true },
	},
	opts = {
		mux = {
			backend = "smart-splits-backend-tmux",
			-- Outside tmux the backend is simply not used
			warn_if_unusable = false,
		},
		-- wrap at the outer edge, as @smart-splits_at_edge does in tmux
		move = { at_edge = "wrap" },
	},
	keys = {
		{ "<M-h>", ss("move_cursor_left"), desc = "Move to the window or tmux pane left" },
		{ "<M-j>", ss("move_cursor_down"), desc = "Move to the window or tmux pane below" },
		{ "<M-k>", ss("move_cursor_up"), desc = "Move to the window or tmux pane above" },
		{ "<M-l>", ss("move_cursor_right"), desc = "Move to the window or tmux pane right" },
		{ "<M-Left>", ss("resize_left"), desc = "Resize: move the border left" },
		{ "<M-Down>", ss("resize_down"), desc = "Resize: move the border down" },
		{ "<M-Up>", ss("resize_up"), desc = "Resize: move the border up" },
		{ "<M-Right>", ss("resize_right"), desc = "Resize: move the border right" },
		{ "<leader><leader>h", ss("swap_buf_left"), desc = "Swap the buffer with the window left" },
		{ "<leader><leader>j", ss("swap_buf_down"), desc = "Swap the buffer with the window below" },
		{ "<leader><leader>k", ss("swap_buf_up"), desc = "Swap the buffer with the window above" },
		{ "<leader><leader>l", ss("swap_buf_right"), desc = "Swap the buffer with the window right" },
	},
}
