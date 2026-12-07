return {
	"yazi.nvim",
	dev = true,
	dependencies = { "plenary.nvim" },
	keys = {
		{ "<leader>nf", "<Cmd>Yazi<CR>", mode = { "n", "v" }, desc = "[N]avigate yazi at the current [F]ile" },
		{ "<C-e>", "<Cmd>Yazi cwd<CR>", desc = "[E]xplore yazi in nvim's CWD" },
		{ "<leader>nl", "<Cmd>Yazi toggle<CR>", desc = "[N]avigate the [L]ast yazi session" },
	},
	opts = {
		-- `nvim <dir>` opens the snacks file picker instead (snacks.lua)
		open_for_directories = false,
		keymaps = {
			show_help = "<f1>",
		},
	},
}
