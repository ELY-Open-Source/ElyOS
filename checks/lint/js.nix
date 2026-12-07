# Every .js, .mjs and .cjs file passes biome's recommended lints plus the unused-code rules in biome.json; warnings fail too. QML's .js files under Quickshell config roots are type-qmllint's.
{ pkgs, lib, ... }:
let
  qmlJs = map (root: lib.fileset.fileFilter (file: file.hasExt "js") (../.. + "/${root}")) (
    import ../lib/qml-roots.nix lib
  );
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ../../biome.json
      (lib.fileset.difference (lib.fileset.fileFilter (
        file:
        lib.any file.hasExt [
          "js"
          "mjs"
          "cjs"
        ]
      ) ../..) (lib.fileset.unions qmlJs))
    ];
  };
in
pkgs.runCommand "lint-js" { nativeBuildInputs = [ pkgs.biome ]; } ''
  cd ${src}
  HOME=$TMPDIR biome lint --error-on-warnings
  touch $out
''
