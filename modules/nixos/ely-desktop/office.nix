# ElyOffice (PRD 4.4 item 1): its apps are installed, and its document apps open the types ElyOffice lists for them by default (D77).
{
  config,
  lib,
  elyPackages,
  ...
}:
let
  office = elyPackages.ely-office;
  documentApps = [
    "ely-doc"
    "ely-table"
    "ely-show"
    "ely-pdf"
    "ely-mark"
  ];
  # packaging/types.tsv rows: app, extension or scheme, MIME type.
  rows = map (lib.splitString "\t") (
    lib.filter (line: line != "") (lib.splitString "\n" (builtins.readFile office.types))
  );
in
# ElyOffice's flake has packages for x86_64-linux only (T72 builds it from source).
lib.mkIf (config.ely.desktop.enable && elyPackages ? ely-office) {
  environment.systemPackages = [ office ];
  xdg.mime.defaultApplications = lib.listToAttrs (
    map (row: lib.nameValuePair (lib.elemAt row 2) "${lib.elemAt row 0}.desktop") (
      lib.filter (row: lib.elem (lib.elemAt row 0) documentApps) rows
    )
  );
}
