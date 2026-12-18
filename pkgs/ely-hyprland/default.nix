# The ely-hyprland plugin (TASKS.md D59), built against the Hyprland it is loaded into so their API hashes match.
{
  lib,
  hyprlandPlugins,
  hyprland,
}:
hyprlandPlugins.mkHyprlandPlugin {
  pluginName = "ely-hyprland";
  version = "0.1";
  inherit hyprland;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = ./main.cpp;
  };
  # Warnings fail the build, which also catches unused code.
  buildPhase = ''
    runHook preBuild
    $CXX -std=c++26 -shared -fPIC -O2 -Wall -Wextra -Werror main.cpp -o ely-hyprland.so $(pkg-config --cflags hyprland lua)
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm444 ely-hyprland.so $out/lib/ely-hyprland.so
    runHook postInstall
  '';
  meta.description = "ElyOS's AI entry and intent-aware workspaces for Hyprland";
}
