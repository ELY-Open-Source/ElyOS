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
        "aarch64-darwin"
      ];
      stages = [
        "lint"
        "type"
        "build"
        "test"
        "rule"
      ];
    in
    {
      # checks/<stage>/<name>.nix -> checks.<system>."<stage>-<name>": a function of { pkgs, lib, self } returning a derivation, or null where it does not apply (`if pkgs.stdenv.hostPlatform.isLinux then <drv> else null`), which leaves no entry.
      checks = lib.genAttrs systems (
        system:
        import ./checks/collect.nix {
          dir = ./checks;
          inherit stages;
          args = {
            pkgs = nixpkgs.legacyPackages.${system};
            inherit lib self;
          };
        }
      );
      formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.nixfmt);
      nixosModules.default = ./modules/nixos/ely-desktop;
      nixosConfigurations = {
        vm = lib.nixosSystem {
          specialArgs = { inherit self; };
          modules = [ ./hosts/vm ];
        };
        preview = lib.nixosSystem {
          specialArgs = { inherit self; };
          modules = [
            ./hosts/vm
            ./hosts/vm/preview.nix
          ];
        };
      };
    };
}
