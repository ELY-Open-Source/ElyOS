# Every tracked .nix file must already be formatted with nixfmt.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.fileFilter (file: file.hasExt "nix") ../..;
  };
in
pkgs.runCommand "lint-format" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
  cd ${src}
  find . -type f -name '*.nix' -print0 | xargs -0 nixfmt --check
  touch $out
''
