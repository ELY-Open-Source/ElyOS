# Declares ely.desktop.boot.enable only; the implementation comes with its own task.
{ lib, ... }:
{
  options.ely.desktop.boot.enable = lib.mkEnableOption "the boot splash and boot menu theme";
}
