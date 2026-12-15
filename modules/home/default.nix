# ElyOS's user layer, applied by home-manager to every normal user at boot and on each system switch (modules/nixos/ely-desktop/home.nix).
{ osConfig, ... }:
{
  imports = [
    ./hyprland.nix
    ./qt.nix
  ];

  home.stateVersion = osConfig.system.stateVersion;
}
