# Declares ely.desktop.lock.enable only; the implementation comes with its own task.
{ lib, ... }:
{
  options.ely.desktop.lock.enable = lib.mkEnableOption "the lock screen";
}
