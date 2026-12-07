# The tools' .mjs files pass biome's recommended lints plus the unused-code rules in biome.json; warnings fail too.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ../../biome.json
      (lib.fileset.fileFilter (file: file.hasExt "mjs") ../../tools)
    ];
  };
in
pkgs.runCommand "lint-js" { nativeBuildInputs = [ pkgs.biome ]; } ''
  cd ${src}
  HOME=$TMPDIR biome lint --error-on-warnings
  touch $out
''
