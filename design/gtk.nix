# The GTK 3 and GTK 4 theme "Ely": GTK's own Adwaita (GTK 3) and Default (GTK 4) theme sources, recompiled with the token colours and radius.
{
  pkgs,
  lib,
  tokens,
}:
let
  inherit (tokens) color radius;
  # Base variables of the sources' _colors.scss; the sources derive the rest (headerbar, backdrop, scrollbars …) from these.
  colors = {
    bg_color = color.bg;
    base_color = color.surface;
    fg_color = color.fg;
    text_color = color.fg;
    insensitive_fg_color = color.fgDisabled;
    borders_color = color.border;
    selected_bg_color = color.focus;
    selected_fg_color = color.onAccent;
    warning_color = color.warning;
    error_color = color.danger;
    destructive_color = color.danger;
    success_color = color.success;
  };
  # Roles the sources have no variable for.
  extraCss = pkgs.writeText "ely-gtk-extra.css" ''
    entry, entry:backdrop { background-color: ${color.sunken}; }
    .dim-label { color: ${color.fgMuted}; opacity: 1; }
  '';
  theme =
    {
      src,
      dir,
      scss,
      target,
    }:
    ''
      mkdir ${target}-src
      tar xf ${src} -C ${target}-src --strip-components=1 --wildcards '*/${dir}'
      (
        cd ${target}-src/${dir}
        ${lib.concatStrings (
          lib.mapAttrsToList (name: value: ''
            set_line _colors.scss ${name} '${value}'
          '') colors
        )}
        set_line _common.scss button_radius '${toString radius.md}px'
        sassc -M -t expanded ${scss} gtk.css
      )
      mkdir -p $out/share/themes/Ely/${target}
      cat ${target}-src/${dir}/gtk.css ${extraCss} > $out/share/themes/Ely/${target}/gtk.css
      cp -r ${target}-src/${dir}/assets $out/share/themes/Ely/${target}/
      # GTK 4 loads gtk-dark.css under a dark colour scheme and falls back to its own theme without it; Ely is dark only.
      ln -s gtk.css $out/share/themes/Ely/${target}/gtk-dark.css
    '';
in
pkgs.runCommand "ely-gtk-theme" { nativeBuildInputs = [ pkgs.sassc ]; } ''
  # Replaces the one top-level "$name: …;" line of a file; fails unless there is exactly one.
  set_line() {
    count=$(grep -c "^\$$2: " "$1" || true)
    if [ "$count" != 1 ]; then
      echo "$PWD/$1: $count top-level lines for \$$2, expected 1" >&2
      exit 1
    fi
    sed -i "s|^\$$2: .*|\$$2: $3;|" "$1"
  }
  ${theme {
    inherit (pkgs.gtk3) src;
    dir = "gtk/theme/Adwaita";
    scss = "gtk-contained-dark.scss";
    target = "gtk-3.0";
  }}
  ${theme {
    inherit (pkgs.gtk4) src;
    dir = "gtk/theme/Default";
    scss = "Default-dark.scss";
    target = "gtk-4.0";
  }}
''
