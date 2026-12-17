# System services the shell reads: NetworkManager for the bar's network status, UPower for its battery.
{
  config,
  lib,
  elyPackages,
  ...
}:
{
  config = lib.mkIf config.ely.desktop.enable {
    networking.networkmanager.enable = true;
    services.upower.enable = true;
    # The default terminal: launches of Terminal=true apps go through xdg-terminal-exec.
    xdg.terminal-exec = {
      enable = true;
      settings.default = lib.mkDefault [ elyPackages.ely-terminal.desktopId ];
    };
    environment.systemPackages = [ elyPackages.ely-terminal ];
  };
}
