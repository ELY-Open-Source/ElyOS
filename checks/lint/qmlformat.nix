# Every tracked .qml file already matches qmlformat's output.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.fileFilter (file: file.hasExt "qml") ../..;
  };
in
pkgs.runCommand "lint-qmlformat" { nativeBuildInputs = [ pkgs.qt6.qtdeclarative ]; } ''
  cd ${src}
  find . -type f -name '*.qml' -exec sh -c '
    status=0
    for file; do qmlformat "$file" | diff -u "$file" - || status=1; done
    exit $status' sh {} +
  touch $out
''
