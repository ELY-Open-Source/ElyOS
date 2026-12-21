# System services the shell reads: NetworkManager for the bar's network status, UPower for its battery; and canberra-gtk-play, which plays its event sounds.
{
  config,
  lib,
  pkgs,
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
    environment.systemPackages = [
      elyPackages.ely-terminal
      pkgs.libcanberra-gtk3
    ];
  };
}
