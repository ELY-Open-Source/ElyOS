# Declares ely.desktop.greeter.enable only; the implementation comes with its own task.
{ lib, ... }:
{
  options.ely.desktop.greeter.enable = lib.mkEnableOption "the graphical greeter";
}
