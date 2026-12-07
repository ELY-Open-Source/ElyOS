# System services the shell reads: NetworkManager for the bar's network status, UPower for its battery.
{ config, lib, ... }:
{
  config = lib.mkIf config.ely.desktop.enable {
    networking.networkmanager.enable = true;
    services.upower.enable = true;
  };
}
