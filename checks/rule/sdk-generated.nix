# The Rust SDK's proxies in pkgs/ely-sdk/rust/src are what pkgs/ely-sdk/rust/generated.nix makes from pkgs/ely-sdk/org.elyos.Ely.xml; on a difference, copy that derivation's files over them.
{ pkgs, ... }:
let
  generated = pkgs.callPackage ../../pkgs/ely-sdk/rust/generated.nix { };
in
pkgs.runCommand "rule-sdk-generated" { } ''
  for file in ${generated}/*.rs; do
    diff -u $file ${../../pkgs/ely-sdk/rust/src}/$(basename $file)
  done
  touch $out
''
