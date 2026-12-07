# Every .js, .mjs and .cjs file passes biome's recommended lints plus the unused-code rules in biome.json; warnings fail too. Scripts for QML are standard ES modules (.mjs with export, no .pragma/.import), so biome checks them as well.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ../../biome.json
      (lib.fileset.fileFilter (
        file:
        lib.any file.hasExt [
          "js"
          "mjs"
          "cjs"
        ]
      ) ../..)
    ];
  };
in
pkgs.runCommand "lint-js" { nativeBuildInputs = [ pkgs.biome ]; } ''
  cd ${src}
  HOME=$TMPDIR biome lint --error-on-warnings
  touch $out
''
