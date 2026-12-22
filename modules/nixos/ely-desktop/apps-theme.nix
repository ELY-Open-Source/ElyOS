# GTK 3, GTK 4 (design/gtk.nix) and Qt (design/kvantum.nix) apps get the token colours, the design font, and the cursor, icon and sound themes of docs/design.md section 15.
{
  config,
  elyPackages,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop;
  cursors = import ../../../design/cursor.nix {
    inherit pkgs;
    inherit (cfg) tokens;
  };
  cursorTheme = cursors.themeName;
  # Rendered in the palette of the tokens this system sets (D80).
  icons = elyPackages.ely-icons.override {
    colors = "${
      (import ../../../design {
        inherit pkgs lib;
        inherit (cfg) tokens;
      }).omarchyTheme
    }/theme/colors.toml";
  };
  iconTheme = icons.themeName;
  sounds = import ../../../design/sound.nix {
    inherit pkgs;
    inherit (cfg) tokens;
  };
  soundTheme = sounds.themeName;
  # GTK and Qt size fonts in points, 72 to 96 px.
  fontSize = lib.strings.floatToString (cfg.tokens.font.size.md * 0.75);
  fontName = "${cfg.tokens.font.family.sans} ${fontSize}";
  gtkTheme = import ../../../design/gtk.nix {
    inherit pkgs lib;
    inherit (cfg) tokens;
  };
  # Read by GTK apps without the GSettings schemas; apps with them, and xdg-desktop-portal-gtk, read the dconf keys below.
  settingsIni = lib.generators.toINI { } {
    Settings = {
      gtk-theme-name = "Ely";
      gtk-icon-theme-name = iconTheme;
      gtk-cursor-theme-name = cursorTheme;
      gtk-sound-theme-name = soundTheme;
      gtk-font-name = fontName;
      gtk-application-prefer-dark-theme = true;
    };
  };
  qtTheme = import ../../../design/kvantum.nix {
    inherit pkgs lib;
    inherit (cfg) tokens;
  };
  # Kvantum 1.1.9 replaces the palette but leaves out Accent, which Qt documents as Highlight unless set.
  kvantum = pkgs.qt6Packages.qtstyleplugin-kvantum.overrideAttrs (old: {
    postPatch = old.postPatch + ''
      substituteInPlace style/polishing.cpp --replace-fail \
        'standardPalette_.setColor(QPalette::Disabled,QPalette::Highlight,col);' \
        'standardPalette_.setColor(QPalette::Disabled,QPalette::Highlight,col); standardPalette_.setColor(QPalette::Accent,col);'
    '';
  });
  # qt6ct colour scheme, for Qt Quick apps, which draw without Kvantum: one colour per QPalette role, in enum order from WindowText to Accent.
  qtRoles =
    text: selectedText: placeholder:
    lib.concatMapStringsSep ", " (name: cfg.tokens.color.${name}) [
      text
      "surface"
      "hover"
      "overlay"
      "sunken"
      "border"
      text
      text
      text
      "surface"
      "bg"
      "shadow"
      "focus"
      selectedText
      "link"
      "link"
      "surface"
      "bg"
      "tooltipBg"
      "tooltipFg"
      placeholder
      "focus"
    ];
  qtColors = lib.generators.toINI { } {
    ColorScheme = {
      active_colors = qtRoles "fg" "onAccent" "fgMuted";
      inactive_colors = qtRoles "fg" "onAccent" "fgMuted";
      disabled_colors = qtRoles "fgDisabled" "fgDisabled" "fgDisabled";
    };
  };
  # qt6ct gives Qt apps the icon theme and the font. Paths under /etc, so they follow each system generation. QSettings reads unquoted commas as lists, so the font is quoted.
  qtSettings = lib.generators.toINI { } {
    Appearance = {
      custom_palette = true;
      color_scheme_path = "/etc/xdg/qt6ct/colors/ely.conf";
      icon_theme = iconTheme;
    };
    Fonts.general = ''"${cfg.tokens.font.family.sans},${fontSize}"'';
  };
in
{
  options.ely.desktop.appsTheme.enable =
    lib.mkEnableOption "the theme for third-party applications"
    // {
      default = true;
    };

  config = lib.mkIf (cfg.enable && cfg.appsTheme.enable) {
    environment = {
      systemPackages = [
        gtkTheme
        cursors
        icons
        sounds
        qtTheme
        pkgs.adwaita-icon-theme
      ];
      pathsToLink = [
        "/share/licenses"
        "/share/Kvantum"
      ];
      etc = {
        "xdg/gtk-3.0/settings.ini".text = settingsIni;
        "xdg/gtk-4.0/settings.ini".text = settingsIni;
        "xdg/qt6ct/qt6ct.conf".text = qtSettings;
        "xdg/qt6ct/colors/ely.conf".text = qtColors;
        "xdg/Kvantum/kvantum.kvconfig".text = lib.generators.toINI { } {
          General.theme = qtTheme.themeName;
        };
      };
      sessionVariables = {
        QT_QPA_PLATFORMTHEME = "qt6ct";
        QT_STYLE_OVERRIDE = "kvantum";
        # Only the plugins: qt6ct's and Kvantum's settings apps are not installed, as the system owns the Qt appearance (D19, D43).
        QT_PLUGIN_PATH = map (plugin: "${plugin}/${pkgs.qt6.qtbase.qtPluginPrefix}") [
          pkgs.qt6Packages.qt6ct
          kvantum
        ];
        # Hyprland draws the cursor for clients that only name a cursor shape, from the Hyprcursor theme; the others load the XCursor one.
        HYPRCURSOR_THEME = cursorTheme;
        XCURSOR_THEME = cursorTheme;
      };
    };
    programs.dconf.profiles.user.databases = [
      {
        settings = {
          "org/gnome/desktop/interface" = {
            gtk-theme = "Ely";
            icon-theme = iconTheme;
            cursor-theme = cursorTheme;
            font-name = fontName;
            color-scheme = "prefer-dark";
          };
          "org/gnome/desktop/sound".theme-name = soundTheme;
        };
      }
    ];
  };
}
