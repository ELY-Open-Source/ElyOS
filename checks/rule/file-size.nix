# No handwritten source file is over 3000 lines; flake.lock (written by nix) and binary files (as grep -I detects them) are not handwritten.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.difference ../.. ../../flake.lock;
  };
in
pkgs.runCommand "rule-file-size" { } ''
  cd ${src}
  find . -type f -print0 | xargs -0 grep -IlZ "" | xargs -0 wc -l | awk '
    { lines = $1; sub(/^ *[0-9]+ /, "") }
    $0 != "total" && lines > 3000 { print $0 ": " lines " lines, over 3000"; over = 1 }
    END { exit over }'
  touch $out
''
