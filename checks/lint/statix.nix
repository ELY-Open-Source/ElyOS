# Every tracked .nix file passes all statix lints.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.fileFilter (file: file.hasExt "nix") ../..;
  };
in
pkgs.runCommand "lint-statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
  statix check ${src}
  touch $out
''
