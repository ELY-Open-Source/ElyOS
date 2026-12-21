# ElyOS's user layer, applied by home-manager to every normal user at boot and on each system switch (modules/nixos/ely-desktop/home.nix).
{ osConfig, ... }:
{
  imports = [
    ./hyprland.nix
    ./qt.nix
    ./theme.nix
  ];

  home.stateVersion = osConfig.system.stateVersion;
  # Apps find Documents and the other user folders only through user-dirs.dirs (TASKS.md D78).
  xdg.userDirs = {
    enable = true;
    createDirectories = true;
  };
}
