{
  description = "ElyOS desktop shell";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      stages = [
        "lint"
        "type"
        "build"
        "test"
        "rule"
      ];
      # checks/<stage>/<name>.nix becomes checks.<system>."<stage>-<name>"; each file is a function of { pkgs, lib, self }.
      stageChecks =
        pkgs: stage:
        let
          dir = ./checks + "/${stage}";
          files = lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".nix" name) (
            if builtins.pathExists dir then builtins.readDir dir else { }
          );
        in
        lib.mapAttrs' (
          name: _:
          lib.nameValuePair "${stage}-${lib.removeSuffix ".nix" name}" (
            import (dir + "/${name}") { inherit pkgs lib self; }
          )
        ) files;
    in
    {
      checks = lib.genAttrs systems (
        system: lib.mergeAttrsList (map (stageChecks nixpkgs.legacyPackages.${system}) stages)
      );
      formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
