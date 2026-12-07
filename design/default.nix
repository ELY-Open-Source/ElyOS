# Everything generated from tokens.json: the Ely.Generated QML module (Theme singleton, compiled shaders) and the Hyprland Lua look-and-feel.
# The NixOS module passes config.ely.desktop.tokens; other callers get tokens.json as is.
{
  pkgs,
  lib,
  tokens ? lib.importJSON ./tokens.json,
}:
let
  inherit (tokens) color motion;

  pascal =
    path:
    lib.concatMapStrings (
      name: lib.toUpper (lib.substring 0 1 name) + lib.substring 1 (lib.stringLength name) name
    ) path;
  isColor = value: builtins.isString value && builtins.match "#[0-9a-fA-F]{6}" value != null;
  qmlType =
    value:
    if isColor value then
      "color"
    else if builtins.isString value then
      "string"
    else if builtins.isList value then
      "list<real>"
    else
      "real";

  # One inline component per token group, so qmllint knows every member of Theme.<group>.<...>.
  components =
    path: group:
    let
      members = lib.mapAttrsToList (
        name: value:
        if builtins.isAttrs value then
          "readonly property ${pascal (path ++ [ name ])}Tokens ${name}: ${pascal (path ++ [ name ])}Tokens {}"
        else if builtins.isList value && value != [ ] && builtins.isAttrs (lib.head value) then
          "readonly property list<${pascal (path ++ [ name ])}Item> ${name}: [${
            lib.concatMapStringsSep ", " (
              item: "${pascal (path ++ [ name ])}Item { ${itemBindings item} }"
            ) value
          }]"
        # QML takes `onAccent: …` beside `accent` for accent's change handler, so on* tokens bind through an alias.
        else if builtins.match "on[A-Z].*" name != null then
          "readonly property QtObject __${name}: QtObject { id: ${name}Value; readonly property ${qmlType value} value: ${builtins.toJSON value} }; readonly property alias ${name}: ${name}Value.value"
        else
          "readonly property ${qmlType value} ${name}: ${builtins.toJSON value}"
      ) group;
      nested = lib.concatLists (
        lib.mapAttrsToList (
          name: value:
          if builtins.isAttrs value then
            components (path ++ [ name ]) value
          else if builtins.isList value && value != [ ] && builtins.isAttrs (lib.head value) then
            [
              "component ${pascal (path ++ [ name ])}Item: QtObject { ${
                lib.concatMapStringsSep "; " (key: "required property ${qmlType (lib.head value).${key}} ${key}") (
                  lib.attrNames (lib.head value)
                )
              } }"
            ]
          else
            [ ]
        ) group
      );
    in
    nested ++ [ "component ${pascal path}Tokens: QtObject { ${lib.concatStringsSep "; " members} }" ];
  itemBindings =
    item:
    lib.concatStringsSep "; " (
      lib.mapAttrsToList (key: value: "${key}: ${builtins.toJSON value}") item
    );

  groups = removeAttrs tokens [ "meta" ];
  themeQml = pkgs.writeText "Theme.qml" ''
    pragma Singleton

    import QtQuick
    import Quickshell

    Singleton {
    ${
      lib.concatMapStrings (line: "    ${line}\n") (
        lib.concatLists (lib.mapAttrsToList (name: value: components [ name ] value) groups)
        ++ lib.mapAttrsToList (
          name: _: "readonly property ${pascal [ name ]}Tokens ${name}: ${pascal [ name ]}Tokens {}"
        ) groups
      )
    }}
  '';
  shadersQml = pkgs.writeText "Shaders.qml" ''
    pragma Singleton

    import QtQuick
    import Quickshell

    Singleton {
        readonly property url grain: Qt.resolvedUrl("grain.frag.qsb")
    }
  '';

  hex2 =
    fraction:
    let
      hex = lib.toLower (lib.toHexString (builtins.floor (fraction * 255 + 0.5)));
    in
    if lib.stringLength hex == 1 then "0${hex}" else hex;
  rgba = value: alpha: "rgba(${lib.toLower (lib.removePrefix "#" value)}${hex2 alpha})";
  lua = builtins.toJSON;
  shadow = lib.last tokens.shadow.floating;
  curve = name: points: ''
    hl.curve(${lua "ely-${name}"}, { type = "bezier", points = { { ${lua (lib.elemAt points 0)}, ${lua (lib.elemAt points 1)} }, { ${lua (lib.elemAt points 2)}, ${lua (lib.elemAt points 3)} } } })
  '';
  animation = leaf: duration: curveName: style: ''
    hl.animation({ leaf = ${lua leaf}, enabled = true, speed = ${lua (duration / 100.0)}, bezier = ${lua "ely-${curveName}"}${
      lib.optionalString (style != null) ", style = ${lua style}"
    } })
  '';
  popin = "popin ${toString (builtins.floor (motion.scale.enter * 100 + 0.5))}%";
in
{
  inherit tokens;

  # Import path entry for `import Ely.Generated`; the shell finds it through QML_IMPORT_PATH.
  qmlModule =
    pkgs.runCommand "ely-generated-qml" { nativeBuildInputs = [ pkgs.qt6.qtshadertools ]; }
      ''
        dir=$out/Ely/Generated
        mkdir -p $dir
        printf '%s\n' 'module Ely.Generated' 'singleton Theme 1.0 Theme.qml' 'singleton Shaders 1.0 Shaders.qml' > $dir/qmldir
        cp ${themeQml} $dir/Theme.qml
        cp ${shadersQml} $dir/Shaders.qml
        qsb --qt6 -o $dir/grain.frag.qsb ${../shell/modules/background/grain.frag}
      '';

  hyprlandLua = ''
    hl.config({
      general = {
        border_size = ${lua tokens.border.width.window},
        gaps_in = ${lua tokens.space.xs},
        gaps_out = ${lua tokens.space.sm},
        col = {
          active_border = ${lua (rgba color.focus 1)},
          inactive_border = ${lua (rgba color.border 1)},
        },
      },
      decoration = {
        rounding = ${lua tokens.radius.xl},
        blur = { enabled = true, size = ${lua tokens.blur.size}, passes = ${lua tokens.blur.passes} },
        shadow = {
          enabled = true,
          range = ${lua shadow.blur},
          offset = { ${lua shadow.x}, ${lua shadow.y} },
          color = ${lua (rgba color.shadow shadow.opacity)},
        },
      },
      animations = { enabled = true },
    })
    ${lib.concatStrings (lib.mapAttrsToList curve motion.curve)}
    ${animation "windowsIn" motion.duration.base "emphasized" popin}
    ${animation "windowsOut" motion.duration.fast "accelerate" popin}
    ${animation "workspaces" motion.duration.slow "standard" "slide"}
    ${animation "fade" motion.duration.fast "standard" null}
    ${animation "border" motion.duration.base "standard" null}
    hl.layer_rule({ name = "ely-blur", match = { namespace = "^ely-(bar|control-center|ai-panel|notifications|launcher|osd)$" }, blur = true, ignore_alpha = ${lua tokens.blur.ignoreAlpha} })
    hl.layer_rule({ name = "ely-no-anim", match = { namespace = "^ely-.+$" }, no_anim = true })
  '';
}
