# The C++ in pkgs/ely-hyprland passes clang-format with its .clang-format.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../../pkgs/ely-hyprland;
    fileset = lib.fileset.unions [
      ../../pkgs/ely-hyprland/.clang-format
      (lib.fileset.fileFilter (file: file.hasExt "cpp") ../../pkgs/ely-hyprland)
    ];
  };
in
pkgs.runCommand "lint-clang-format" { nativeBuildInputs = [ pkgs.clang-tools ]; } ''
  cd ${src}
  find . -type f -name '*.cpp' -print0 | xargs -0 clang-format --dry-run --Werror
  touch $out
''
