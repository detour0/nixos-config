{
  programs.yazi = {
    enable = true;
    enableZshIntegration = true;
    shellWrapperName = "y";
    theme.flavor.dark = "everforest-medium";
    flavors."everforest-medium" = ../../../dotfiles/yazi/flavors/everforest-medium;
    settings.mgr.ratio = [
      2
      5
      5
    ];
  };
}
