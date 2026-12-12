{ lib, ... }:
{
  programs.starship = {
    enable = true;
    enableZshIntegration = true;
    settings = {
      palette = "everforest_dark_hard";
      add_newline = false;
      format = lib.concatStrings [
        "$all"
        "$line_break"
        "$username"
        "$character"
      ];
      fill = {
        symbol = ".";
      };
      # right_format = "$cmd_duration"; # Doesn't work with bash
      directory = {
        truncation_symbol = "../";
      };
      cmd_duration = {
        min_time = 1;
        show_milliseconds = true;
      };
      username = {
        style_user = "bright-white bold";
        style_root = "bright-red bold";
      };
      # Everforest dark, hard background (Neovim: everforest_background = "hard"). The ANSI names
      # (red, green, ...) are mapped too, so every module that styles with them follows the palette.
      palettes = {
        everforest_dark_hard = {
          bg_dim = "#1e2326";
          bg0 = "#272e33";
          bg1 = "#2e383c";
          bg2 = "#374145";
          bg3 = "#414b50";
          bg4 = "#495156";
          bg5 = "#4f5b58";
          fg = "#d3c6aa";
          red = "#e67e80";
          orange = "#e69875";
          yellow = "#dbbc7f";
          green = "#a7c080";
          aqua = "#83c092";
          blue = "#7fbbb3";
          purple = "#d699b6";
          grey0 = "#7a8478";
          grey1 = "#859289";
          grey2 = "#9da9a0";
          # ANSI names used by starship's default styles
          black = "#272e33";
          white = "#d3c6aa";
          cyan = "#83c092";
          bright-black = "#7a8478";
          bright-red = "#e67e80";
          bright-green = "#a7c080";
          bright-yellow = "#dbbc7f";
          bright-blue = "#7fbbb3";
          bright-purple = "#d699b6";
          bright-cyan = "#83c092";
          bright-white = "#d3c6aa";
        };
      };
    };
  };
}
