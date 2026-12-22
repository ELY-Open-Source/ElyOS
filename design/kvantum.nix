# The Kvantum theme "Ely" for Qt apps: catppuccin-kvantum's drawings and layout in the token colours. A colour of theirs with no token here fails the build.
{
  pkgs,
  lib,
  tokens,
}:
let
  inherit (tokens) color;
  themeName = "Ely";
  source = pkgs.catppuccin-kvantum;
  sourceName = "catppuccin-frappe-blue";
  # Greys and black of leftover shadows and gradients, which stay.
  kept = lib.genAttrs [
    "#000000"
    "#141414"
    "#31363B"
    "#7F7F7F"
    "#919191"
    "#999999"
    "#A6A6A6"
    "#B4B4B4"
    "#B6B6B6"
    "#BEBEBE"
    "#BFBFBF"
    "#D2D2D2"
    "#D6D6D6"
    "#DCDCDC"
    "#EAEAEA"
  ] lib.id;
  border."#303446" = color.border;
  mark = {
    "#C6D0F5" = color.onAccent;
    "#303446" = color.onAccent;
  };
  colors = {
    svg = kept // {
      "#303446" = color.bg;
      "#292C3C" = color.bg;
      "#414559" = color.surface;
      "#51576D" = color.active;
      "#626880" = color.borderStrong;
      "#737994" = color.fgSubtle;
      "#A5ADCE" = color.fgMuted;
      "#C6D0F5" = color.fg;
      "#8CAAEE" = color.focus;
      "#839EDD" = color.focus;
      "#CA9EE6" = color.focus;
      "#E78284" = color.danger;
    };
    # What a colour means in one element, by the start of the element's name; the longest name wins.
    elements = {
      button = border // {
        "#626880" = color.hover;
      };
      header."#292C3C" = color.overlay;
      lineedit = border // {
        "#414559" = color.sunken;
      };
      menu = border;
      # Outlines on a hovered item.
      menu-checkbox."#303446" = color.fgMuted;
      menu-radio."#303446" = color.fgMuted;
      menuitem."#626880" = color.hover;
      scrollbarslider."#51576D" = color.borderStrong;
      tooltip = {
        "#292C3C" = color.border;
        "#414559" = color.tooltipBg;
      };
      checkbox-checked = mark;
      checkbox-tristate = mark;
      menu-checkbox-checked = mark;
      menu-checkbox-tristate = mark;
      radio-checked = mark;
      menu-radio-checked = mark;
    };
    # The dark text is on the accent.
    text = {
      "#C6D0F5" = color.fg;
      "#949CBB" = color.fgMuted;
      "#8CAAEE" = color.focus;
      "#292C3C" = color.onAccent;
    };
    general = {
      "window.color" = color.bg;
      "base.color" = color.surface;
      "alt.base.color" = color.surface;
      "button.color" = color.surface;
      "light.color" = color.hover;
      "mid.light.color" = color.overlay;
      "dark.color" = color.sunken;
      "mid.color" = color.border;
      "shadow.color" = color.shadow;
      "highlight.color" = color.focus;
      "tooltip.base.color" = color.tooltipBg;
      "text.color" = color.fg;
      "window.text.color" = color.fg;
      "button.text.color" = color.fg;
      "disabled.text.color" = color.fgDisabled;
      "tooltip.text.color" = color.tooltipFg;
      "highlight.text.color" = color.onAccent;
      "link.color" = color.link;
      "link.visited.color" = color.link;
    };
  };
in
pkgs.runCommand "ely-kvantum"
  {
    nativeBuildInputs = [ pkgs.python3 ];
    passthru = { inherit themeName; };
  }
  ''
    dir=$out/share/Kvantum/${themeName}
    mkdir -p $dir
    from=${source}/share/Kvantum/${sourceName}/${sourceName}
    python3 ${./kvantum.py} $from.svg $from.kvconfig ${pkgs.writeText "kvantum-colors.json" (builtins.toJSON colors)} ${themeName} $dir
    install -Dm444 ${source.src}/LICENSE $out/share/licenses/ely-kvantum/LICENSE
  ''
