# Type-checks every .qml file, and the .js/.mjs under Quickshell config roots, against Qt's, Quickshell's and the repository's own types, with the whole source as input; .qmllint.ini makes every category an error.
{ pkgs, lib, ... }:
let
  inherit (pkgs) quickshell;
  qtQml = "${pkgs.qt6.qtdeclarative}/lib/qt-6/qml";
  roots = import ../lib/qml-roots.nix lib;
  lockShared = import ../../lock/shared.nix;
  greeterShared = import ../../greeter/shared.nix;
  # Ely.Generated (Theme, compiled shaders) reaches the shell through QML_IMPORT_PATH at run time (modules/nixos/ely-desktop/hyprland.nix).
  generatedQml = (import ../../design { inherit pkgs lib; }).qmlModule;
  src = lib.fileset.toSource {
    root = ../..;
    fileset = ../..;
  };
  # Mirrors Quickshell's runtime Wayland registration of a creatable PanelWindow (src/wayland/init.cpp), which its static qmltypes lack.
  overlayQmldir = pkgs.writeText "qmldir" ''
    module Quickshell._WaylandOverlay
    typeinfo overlay.qmltypes
    depends Quickshell._Window
  '';
  overlayTypes = pkgs.writeText "overlay.qmltypes" ''
    import QtQuick.tooling 1.2
    Module {
        Component {
            name: "qs::wayland::layershell::WaylandPanelInterface"
            accessSemantics: "reference"
            prototype: "PanelWindowInterface"
            exports: ["Quickshell._WaylandOverlay/PanelWindow 1.0"]
            exportMetaObjectRevisions: [256]
        }
    }
  '';
  # The type AuthFlow.selectedIdentity has (src/services/polkit/identity.hpp), which the module's qmltypes name but lack.
  identityType = pkgs.writeText "identity.qmltypes" ''
        Component {
            name: "qs::service::polkit::Identity"
            accessSemantics: "reference"
            prototype: "QObject"
            Property { name: "id"; type: "uint"; read: "id"; index: 0; isReadonly: true; isPropertyConstant: true }
            Property { name: "string"; type: "QString"; read: "name"; index: 1; isReadonly: true; isPropertyConstant: true }
            Property { name: "displayName"; type: "QString"; read: "displayName"; index: 2; isReadonly: true; isPropertyConstant: true }
            Property { name: "isGroup"; type: "bool"; read: "isGroup"; index: 3; isReadonly: true; isPropertyConstant: true }
        }
    }
  '';
  quickshellQml = pkgs.runCommand "quickshell-qmllint-types" { } ''
    cp -r --no-preserve=mode ${quickshell}/lib/qt-6/qml $out
    mkdir $out/Quickshell/_WaylandOverlay
    cp ${overlayQmldir} $out/Quickshell/_WaylandOverlay/qmldir
    cp ${overlayTypes} $out/Quickshell/_WaylandOverlay/overlay.qmltypes
    echo 'import Quickshell._WaylandOverlay' >> $out/Quickshell/qmldir
    polkit=$out/Quickshell/Services/Polkit/quickshell-service-polkit.qmltypes
    sed -i -e 's/type: "\(AuthFlow\|Identity\)"/type: "qs::service::polkit::\1"/' -e '$d' $polkit
    cat ${identityType} >> $polkit
  '';
in
if lib.meta.availableOn pkgs.stdenv.hostPlatform quickshell then
  pkgs.runCommand "type-qmllint"
    {
      nativeBuildInputs = [
        pkgs.qt6.qtdeclarative
        pkgs.jq
      ];
    }
    ''
      cp -r --no-preserve=mode ${src} work
      cd work
      # The lock screen's config root, with the shell files it shares copied in as modules/nixos/ely-desktop/lock.nix builds it.
      for path in ${lib.escapeShellArgs lockShared}; do
        mkdir -p "lock/$(dirname "$path")"
        cp "shell/$path" "lock/$path"
      done
      # The same for the greeter's config root (modules/nixos/ely-desktop/greeter.nix).
      for path in ${lib.escapeShellArgs greeterShared}; do
        mkdir -p "greeter/$(dirname "$path")"
        cp "shell/$path" "greeter/$path"
      done
      work=$PWD
      mkdir reports imports
      lint() {
        report=$1
        shift
        qmllint -I ${qtQml} -I ${quickshellQml} -I ${generatedQml} "$@" --json "reports/$report.json" || status=1
      }
      status=0
      n=0
      for root in ${lib.escapeShellArgs roots}; do
        n=$((n + 1))
        # Local types follow Quickshell (src/core/scan.cpp): no handwritten qmldir; a singleton is an uppercase .qml with `pragma Singleton`, used bare in its directory or via `import qs.<subdir>`.
        while IFS= read -r -d "" dir; do
          test -e "$dir/qmldir" && continue
          rel=''${dir#"$root"}
          {
            if [[ $rel =~ ^[A-Za-z0-9_/]*$ ]]; then echo "module qs$(echo "$rel" | tr / .)"; fi
            for file in "$dir"/[A-Z]*.qml; do
              test -e "$file" || continue
              prefix=
              if grep -qx '[[:space:]]*//@ pragma Internal[[:space:]]*' "$file"; then prefix="internal "; fi
              if grep -qx '[[:space:]]*pragma Singleton[[:space:]]*' "$file"; then prefix+="singleton "; fi
              name=$(basename "$file" .qml)
              echo "$prefix$name 1.0 $name.qml"
            done
          } > "$dir/qmldir"
        done < <(find "$root" -type d -print0)
        mkdir "imports/$n"
        ln -s "$work/$root" "imports/$n/qs"
        # qmllint only matches a file to its directory's qmldir when given an absolute path.
        mapfile -d "" files < <(find "$work/$root" -type f \( -name '*.qml' -o -name '*.js' -o -name '*.mjs' \) -print0)
        lint "root-$n" -I "imports/$n" "''${files[@]}"
      done
      outside=()
      while IFS= read -r -d "" file; do
        inRoot=0
        for root in ${lib.escapeShellArgs roots}; do
          if [[ $file == "$root"/* ]]; then inRoot=1; fi
        done
        if [ $inRoot = 0 ]; then outside+=("$work/$file"); fi
      done < <(find . -path ./reports -prune -o -path ./imports -prune -o -type f -name '*.qml' -print0)
      if [ ''${#outside[@]} -gt 0 ]; then lint outside "''${outside[@]}"; fi
      # qmllint exits 0 for findings in .js files, so the JSON reports decide.
      jq -r --arg work "$work/" '.files[] | .filename as $f | .warnings[] | select(.type != "info")
        | "\($f | ltrimstr($work)):\(.line):\(.column): \(.message) [\(.id)]"' reports/*.json
      test $status = 0
      jq -se 'all(.[].files[]; .success and all(.warnings[]; .type == "info"))' reports/*.json > /dev/null
      touch $out
    ''
else
  null
