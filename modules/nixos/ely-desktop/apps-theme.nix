# Declares ely.desktop.appsTheme.enable only; the implementation comes with its own task.
{ lib, ... }:
{
  options.ely.desktop.appsTheme.enable = lib.mkEnableOption "the theme for third-party applications";
}
