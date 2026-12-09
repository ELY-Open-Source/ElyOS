# GTK 3, GTK 4 (design/gtk.nix) and Qt (qt6ct) apps get the token colours, the design font, and the cursor and icon themes of docs/design.md section 15.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop;
  cursorTheme = "phinger-cursors-dark";
  iconTheme = "Adwaita";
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
      gtk-font-name = fontName;
      gtk-application-prefer-dark-theme = true;
    };
  };
  # qt6ct colour scheme: one colour per QPalette role, in enum order from WindowText to Accent.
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
  # A palette has one Base for views and inputs; inputs get the sunken token here, as `entry` does in design/gtk.nix.
  qtStyleSheet = ''
    QLineEdit { background-color: ${cfg.tokens.color.sunken}; }
  '';
  # Paths under /etc, so they follow each system generation. QSettings reads unquoted commas as lists, so the font is quoted.
  qtSettings = lib.generators.toINI { } {
    Appearance = {
      style = "Fusion";
      custom_palette = true;
      color_scheme_path = "/etc/xdg/qt6ct/colors/ely.conf";
      icon_theme = iconTheme;
    };
    Fonts.general = ''"${cfg.tokens.font.family.sans},${fontSize}"'';
    Interface.stylesheets = "/etc/xdg/qt6ct/qss/ely.qss";
  };
  # phinger-cursors ships no license file (docs/design.md section 15); author and name from the theme's index.theme.
  cursorLicense = pkgs.runCommand "ely-cursor-license" { } ''
    dir=$out/share/licenses/phinger-cursors
    install -Dm444 ${pkgs.spdx-license-list-data.text}/text/CC-BY-SA-4.0.txt $dir/CC-BY-SA-4.0.txt
    cat > $dir/ATTRIBUTION <<EOF
    Phinger Cursors (dark), by Philipp Schaffrath (phisch): ${pkgs.phinger-cursors.meta.homepage}
    Licensed under CC-BY-SA-4.0; used unmodified.
    EOF
  '';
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
        pkgs.phinger-cursors
        pkgs.adwaita-icon-theme
        cursorLicense
      ];
      pathsToLink = [ "/share/licenses" ];
      etc = {
        "xdg/gtk-3.0/settings.ini".text = settingsIni;
        "xdg/gtk-4.0/settings.ini".text = settingsIni;
        "xdg/qt6ct/qt6ct.conf".text = qtSettings;
        "xdg/qt6ct/colors/ely.conf".text = qtColors;
        "xdg/qt6ct/qss/ely.qss".text = qtStyleSheet;
      };
      sessionVariables = {
        QT_QPA_PLATFORMTHEME = "qt6ct";
        # Only the plugins: the qt6ct settings app is not installed, as the system owns the Qt appearance (D19).
        QT_PLUGIN_PATH = [ "${pkgs.qt6Packages.qt6ct}/${pkgs.qt6.qtbase.qtPluginPrefix}" ];
        # Hyprland draws the cursor for clients that only name a cursor shape.
        XCURSOR_THEME = cursorTheme;
      };
    };
    # qt6ct reads only ~/.config/qt6ct/qt6ct.conf and copies the system file there once; a link makes every user follow the system file.
    systemd.user.services.ely-qt6ct-config = {
      description = "Link the user's qt6ct configuration to the system one";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = "!@system";
      serviceConfig.Type = "oneshot";
      script = ''
        dir=''${XDG_CONFIG_HOME:-$HOME/.config}/qt6ct
        mkdir -p "$dir"
        ln -sfn /etc/xdg/qt6ct/qt6ct.conf "$dir/qt6ct.conf"
        echo "linked $dir/qt6ct.conf to /etc/xdg/qt6ct/qt6ct.conf"
      '';
    };
    programs.dconf.profiles.user.databases = [
      {
        settings."org/gnome/desktop/interface" = {
          gtk-theme = "Ely";
          icon-theme = iconTheme;
          cursor-theme = cursorTheme;
          font-name = fontName;
          color-scheme = "prefer-dark";
        };
      }
    ];
  };
}
