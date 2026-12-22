# qt6ct reads only ~/.config/qt6ct/qt6ct.conf, and Kvantum prefers ~/.config/Kvantum/kvantum.kvconfig; links to the fixed system paths make the user follow the system's Qt appearance across switches (D19, D38, D43).
{
  config,
  lib,
  osConfig,
  ...
}:
{
  config = lib.mkIf osConfig.ely.desktop.appsTheme.enable {
    xdg.configFile =
      lib.genAttrs
        [
          "qt6ct/qt6ct.conf"
          "Kvantum/kvantum.kvconfig"
        ]
        (name: {
          source = config.lib.file.mkOutOfStoreSymlink "/etc/xdg/${name}";
          # Skips the collision check, so a second file put here replaces the older .pre-ely backup instead of failing activation (D38).
          force = true;
        });
  };
}
