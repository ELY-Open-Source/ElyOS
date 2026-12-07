# Declares ely.desktop.ai.enable only; the implementation comes with its own task.
{ lib, ... }:
{
  options.ely.desktop.ai.enable = lib.mkEnableOption "the AI integration of the desktop";
}
