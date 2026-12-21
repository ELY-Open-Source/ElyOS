# The cursor theme "ely-cursors": phinger-cursors' SVG drawings in the token colours, as a Hyprcursor theme, which Hyprland draws at any scale, and as an XCursor theme for the clients that load their own cursors.
{
  pkgs,
  tokens,
}:
let
  inherit (tokens) color;
  themeName = "ely-cursors";
  # Every colour phinger-cursors-dark draws with; its white outline is `outline`.
  colors = {
    "#0D0D0D" = color.wallpaper.base;
    "#FBFBFB" = color.onAccent;
    "#3B78F1" = color.focus;
    "#29CC52" = color.success;
    "#E24B4B" = color.danger;
    "#FFA200" = color.warning;
    "#7643E1" = color.ansi.magenta;
    "#F4E434" = color.ansi.cyan;
    outline = color.fg;
  };
in
pkgs.runCommand themeName
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.librsvg
      pkgs.xcursorgen
      pkgs.hyprcursor
    ];
    passthru = { inherit themeName; };
  }
  ''
    python3 ${./cursor.py} ${pkgs.phinger-cursors}/share/icons/phinger-cursors-dark/cursors_scalable ${pkgs.writeText "cursor-colors.json" (builtins.toJSON colors)} ${themeName} work
    # The packed files keep the drawings' times, so one time for all makes the build repeatable.
    find work -exec touch -h -d 1980-01-02 {} +
    mkdir packed
    hyprcursor-util --create work/hyprcursor --output packed
    dir=$out/share/icons/${themeName}
    mkdir -p $dir
    cp -r work/xcursor/. packed/theme_${themeName}/. $dir

    # phinger-cursors ships no license file (docs/design.md section 15); author and name from the theme's index.theme.
    licenses=$out/share/licenses/${themeName}
    install -Dm444 ${pkgs.spdx-license-list-data.text}/text/CC-BY-SA-4.0.txt $licenses/CC-BY-SA-4.0.txt
    cat > $licenses/ATTRIBUTION <<END
    Phinger Cursors (dark), by Philipp Schaffrath (phisch): ${pkgs.phinger-cursors.meta.homepage}
    Colours changed by ElyOS. Licensed under CC-BY-SA-4.0, as is this version.
    END
  ''
