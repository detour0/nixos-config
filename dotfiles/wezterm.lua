local wezterm = require("wezterm")
local config = wezterm.config_builder()

-- config.color_scheme = "catppuccin-mocha"
-- config.color_scheme = "Kanagawa Dragon (Gogh)"
config.color_scheme = "Everforest Dark Hard (Gogh)"

config.use_fancy_tab_bar = false
-- config.hide_tab_bar_if_only_one_tab = true

config.window_decorations = "NONE"
config.enable_wayland = true -- fixes problems with tab/title bar

config.window_background_opacity = 0.95
config.font_size = 11.0
config.adjust_window_size_when_changing_font_size = false

-- Ctrl+Backspace deletes the word before the cursor: send Ctrl+W, which shells, Neovim's insert mode and its
-- command line all read that way. The default ^H reaches Neovim 0.12 as Backspace with a Ctrl flag, which no
-- <C-h> map matches, so it deleted one character.
config.keys = {
	{ key = "Backspace", mods = "CTRL", action = wezterm.action.SendString("\x17") },
}

return config
