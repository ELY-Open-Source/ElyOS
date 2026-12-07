# Type-checks every tracked .qml file against Qt's and Quickshell's QML types; .qmllint.ini makes every category an error.
{ pkgs, lib, ... }:
let
  inherit (pkgs) quickshell;
  qtQml = "${pkgs.qt6.qtdeclarative}/lib/qt-6/qml";
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ../../.qmllint.ini
      (lib.fileset.fileFilter (file: file.hasExt "qml") ../..)
    ];
  };
  # Mirrors Quickshell's runtime Wayland registration of a creatable PanelWindow (src/wayland/init.cpp), which its static qmltypes lack.
  overlayQmldir = pkgs.writeText "qmldir" ''
    module Quickshell._WaylandOverlay
    typeinfo overlay.qmltypes
    depends Quickshell._Window
  '';
  overlayTypes = pkgs.writeText "overlay.qmltypes" ''
    import QtQuick.tooling 1.2
    Module {
        Component {
            name: "qs::wayland::layershell::WaylandPanelInterface"
            accessSemantics: "reference"
            prototype: "PanelWindowInterface"
            exports: ["Quickshell._WaylandOverlay/PanelWindow 1.0"]
            exportMetaObjectRevisions: [256]
        }
    }
  '';
  quickshellQml = pkgs.runCommand "quickshell-qmllint-types" { } ''
    cp -r --no-preserve=mode ${quickshell}/lib/qt-6/qml $out
    mkdir $out/Quickshell/_WaylandOverlay
    cp ${overlayQmldir} $out/Quickshell/_WaylandOverlay/qmldir
    cp ${overlayTypes} $out/Quickshell/_WaylandOverlay/overlay.qmltypes
    echo 'import Quickshell._WaylandOverlay' >> $out/Quickshell/qmldir
  '';
in
if lib.meta.availableOn pkgs.stdenv.hostPlatform quickshell then
  pkgs.runCommand "type-qmllint" { nativeBuildInputs = [ pkgs.qt6.qtdeclarative ]; } ''
    cd ${src}
    find . -type f -name '*.qml' -print0 | xargs -0 qmllint -I ${qtQml} -I ${quickshellQml}
    touch $out
  ''
else
  null
