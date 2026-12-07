# No tracked .nix file has unused bindings or lambda arguments.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.fileFilter (file: file.hasExt "nix") ../..;
  };
in
pkgs.runCommand "rule-deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
  cd ${src}
  find . -type f -name '*.nix' -print0 | xargs -0 deadnix --fail
  touch $out
''
