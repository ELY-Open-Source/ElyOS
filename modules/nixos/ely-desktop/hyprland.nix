# Declares ely.desktop.hyprland.enable only; the implementation comes with its own task.
{ lib, ... }:
{
  options.ely.desktop.hyprland.enable = lib.mkEnableOption "the ElyOS Hyprland configuration";
}
