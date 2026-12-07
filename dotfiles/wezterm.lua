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
config.font_size = 10.0
config.adjust_window_size_when_changing_font_size = false

return config
