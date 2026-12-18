# No handwritten source file is over 1000 lines; handwritten source is exactly the extensions below, so docs (.md) and data (.json, .svg, .lock) are not counted.
{ pkgs, lib, ... }:
let
  sourceExtensions = [
    "nix"
    "qml"
    "js"
    "mjs"
    "cjs"
    "lua"
    "frag"
    "vert"
    "glsl"
    "py"
    "sh"
    "script"
    "pl"
    "rs"
    "cpp"
  ];
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.fileFilter (file: lib.any file.hasExt sourceExtensions) ../..;
  };
in
pkgs.runCommand "rule-file-size" { nativeBuildInputs = [ pkgs.gawk ]; } ''
  cd ${src}
  find . -type f -print0 | xargs -0 awk '
    FNR == 1001 { print FILENAME ": over 1000 lines"; over = 1; nextfile }
    END { exit over }'
  touch $out
''
