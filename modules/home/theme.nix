# ELY apps follow ElyOS's theme through the folder they read Omarchy's from, laid out as Omarchy does: `current` a folder, `theme` linked in it (TASKS.md T73, D79).
{
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  design = import ../../design {
    inherit pkgs lib;
    inherit (osConfig.ely.desktop) tokens;
  };
in
{
  home.file = {
    ".local/state/omarchy/current/theme".source = "${design.omarchyTheme}/theme";
    ".local/state/omarchy/current/theme.name".source = "${design.omarchyTheme}/theme.name";
  };
}
