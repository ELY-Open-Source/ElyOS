# qt6ct reads only ~/.config/qt6ct/qt6ct.conf; a link to the fixed system path makes the user follow the system's Qt appearance across switches (D19, D38).
{
  config,
  lib,
  osConfig,
  ...
}:
{
  config = lib.mkIf osConfig.ely.desktop.appsTheme.enable {
    xdg.configFile."qt6ct/qt6ct.conf" = {
      source = config.lib.file.mkOutOfStoreSymlink "/etc/xdg/qt6ct/qt6ct.conf";
      # Skips the collision check, so a second file put here replaces the older .pre-ely backup instead of failing activation (D38).
      force = true;
    };
  };
}
